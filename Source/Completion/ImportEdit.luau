--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Places generated import lines into a document as one text edit ending at the cursor.
        A clean import block is re-rendered with the new lines; otherwise each run of lines of one section
        is inserted at the first position that keeps it in its section, above the usage and below every
        binding it reads.

    Invariants:
        - Generated lines never land inside a statement.
        - An edit that ImportSafety rejects is replaced by plain completion of the typed name.
]]

local CompletionContext = require("./Context")
local CompletionComments = require("./Comments")
local EditPlan = require("./EditPlan")
local ImportModel = require("./ImportModel")
local IsSafe = require("./ImportSafety")
local Renderer = require("./Renderer")

local ProjectCandidates = require("@Project/Candidates")
local DocumentRegistry = require("@Documents/Registry")
local DocumentStructure = require("@Documents/Structure")
local SettingsStore = require("@Settings/Store")
local SettingsSnapshot = require("@Settings/Snapshot")

type TextEdit = EditPlan.TextEdit
type Kind = ProjectCandidates.Kind

type Request = {
	Settings: SettingsStore.Store,
	Cache: DocumentRegistry.Cache,
	Context: CompletionContext.Result,
}

-- Everything the placement stages read about the document and the request.
type Placement = {
	Settings: SettingsStore.Store,
	Lines: {string},
	Structure: DocumentStructure.Index,
	Context: CompletionContext.Result,
	Kind: Kind,
	ImportLine: string,
	SourceInsertText: string,
	ManagedComments: {[string]: boolean},
	ImportStartLine: number,
	ImportEndLine: number,
	-- Import records inside the block, ordered by line.
	BlockImports: {DocumentStructure.ImportRecord},
	-- Last line of the statement declaring the latest binding the lines read; 0 when they read none.
	DependencyEndLine: number,
	TrimTrailingBlanks: boolean,
}

-- Generated lines inserted together at Line; Kind is the section they are placed and padded for.
type Group = {
	Kind: Kind,
	Text: string,
	Line: number,
	OpensSection: boolean,
}

local function IsBlank(Text: string?): boolean
	return Text == nil or not string.find(Text, "%S")
end

local function IsManagedComment(Comments: {[string]: boolean}, Text: string?): boolean
	local Comment = if Text then CompletionComments.Normalize(Text) else nil

	return Comment ~= nil and Comments[Comment] == true
end

-- Whether Line starts in code with a comment the user wrote: no directive and no managed section comment.
local function IsUserComment(Placement: Placement, Line: number): boolean
	local Text = Placement.Lines[Line]

	if Text == nil or IsManagedComment(Placement.ManagedComments, Text) or not Placement.Structure:IsCodeLine(Line) then
		return false
	end

	local Trimmed = CompletionComments.Trim(Text)

	return string.sub(Trimmed, 1, 2) == "--" and string.sub(Trimmed, 1, 3) ~= "--!"
end

-- Whether every comment line of Text already appears in the document, in any spacing.
local function HasComments(Lines: {string}, Text: string): boolean
	local Missing: {[string]: boolean} = {}
	local MissingCount = 0

	for Wanted in string.gmatch(Text, "[^\n]+") do
		local Comment = CompletionComments.Normalize(Wanted) :: string

		if not Missing[Comment] then
			Missing[Comment] = true
			MissingCount += 1
		end
	end

	for _, Line in Lines do
		if MissingCount == 0 then
			break
		end

		-- Only a line starting with `--` normalizes to a comment; the cheap test skips the rest.
		local Comment = if string.find(Line, "^%s*%-%-") then CompletionComments.Normalize(Line) else nil

		if Comment and Missing[Comment] then
			Missing[Comment] = nil
			MissingCount -= 1
		end
	end

	return MissingCount == 0
end

local function ReplaceToCursor(Context: CompletionContext.Result, StartLine: number, NewText: string): TextEdit
	return {
		["newText"] = NewText,
		["replace"] = {
			["start"] = {
				["line"] = StartLine,
				["character"] = 1,
			},
			["end"] = {
				["line"] = Context.Position.Line,
				["character"] = Context.Position.Character,
			},
		},
	}
end

-- Source lines from StartLine up to the cursor, with the typed word replaced by InsertText.
local function BuildSourceText(Placement: Placement, StartLine: number): string
	local Context = Placement.Context
	local CurrentPrefix = string.sub(Context.LineText, 1, Context.Position.Character - 1)
	local KeepLength = math.max(0, #CurrentPrefix - Context.ReplaceLength)
	local UsageText = `{string.sub(CurrentPrefix, 1, KeepLength)}{Placement.SourceInsertText}`

	if StartLine >= Context.Position.Line then
		return UsageText
	end

	return `{table.concat(Placement.Lines, "\n", StartLine, Context.Position.Line - 1)}\n{UsageText}`
end

-- Whether the usage line keeps text after the cursor, which must stay on a line of its own.
local function HasTextAfterCursor(Placement: Placement): boolean
	local Context = Placement.Context

	return not IsBlank(string.sub(Context.LineText, Context.Position.Character))
end

-- First line kept as source text: blank lines before EndLine are dropped when trimming.
local function SkipBlankLines(Placement: Placement, Line: number, EndLine: number): number
	local SourceStartLine = Line

	if Placement.TrimTrailingBlanks then
		while SourceStartLine < EndLine and IsBlank(Placement.Lines[SourceStartLine]) do
			SourceStartLine += 1
		end
	end

	return SourceStartLine
end

-- Managed section comments directly above the block belong to it.
local function FindManagedBlockStart(Placement: Placement): number
	local StartLine = Placement.ImportStartLine
	local SawComment = false

	for Line = Placement.ImportStartLine - 1, 1, -1 do
		local Text = Placement.Lines[Line]

		if IsBlank(Text) then
			StartLine = Line
		elseif IsManagedComment(Placement.ManagedComments, Text) then
			StartLine = Line
			SawComment = true
		else
			break
		end
	end

	return if SawComment then StartLine else Placement.ImportStartLine
end

-- Where a rendered block starts and the text before it: one blank line below the header comments and directives.
-- Without trimming, an existing gap is kept; blank lines above a file without a header are dropped when trimming.
local function ReadHeaderGap(Placement: Placement, StartLine: number): (number, string)
	local Lines = Placement.Lines
	local GapStart = StartLine

	while GapStart > 1 and IsBlank(Lines[GapStart - 1]) do
		GapStart -= 1
	end

	if GapStart == 1 then
		return if Placement.TrimTrailingBlanks then 1 else StartLine, ""
	elseif Placement.TrimTrailingBlanks or GapStart == StartLine then
		return GapStart, "\n"
	end

	return StartLine, ""
end

-- A block can be re-rendered when it holds only one-line imports that each declare one name, blank lines and
-- managed comments; anything else could not be written back as the user wrote it.
local function CanRenderBlock(Placement: Placement): boolean
	if Placement.ImportEndLine < Placement.ImportStartLine or #Placement.BlockImports == 0 then
		return false
	end

	local Lines = Placement.Lines
	local ImportLines: {[number]: boolean} = {}

	for _, Record in Placement.BlockImports do
		local Line = Record.Position.x

		if ImportLines[Line] or Placement.Structure:GetStatementEndLine(Lines, Line) ~= Line then
			return false
		end

		ImportLines[Line] = true
	end

	for Line = Placement.ImportStartLine, Placement.ImportEndLine do
		local Text = Lines[Line]

		if not IsBlank(Text) and not ImportLines[Line] and not IsManagedComment(Placement.ManagedComments, Text) then
			return false
		end
	end

	return true
end

-- Returns the latest line declaring a binding that the generated lines read, or 0.
local function FindDependencyLine(Structure: DocumentStructure.Index, ImportLine: string, CursorLine: number): number
	local Generated: {[string]: boolean} = {}
	local DependencyLine = 0

	for Line in string.gmatch(ImportLine, "[^\n]+") do
		for Name in DocumentStructure.ReadValueNames(Line) do
			if not Generated[Name] then
				DependencyLine = math.max(DependencyLine, Structure:GetVisibleBindingLine(Name, CursorLine) or 0)
			end
		end

		local Name = DocumentStructure.ReadDeclaration(Line)

		if Name then
			Generated[Name] = true
		end
	end

	return DependencyLine
end

-- The last line of the statement declaring DependencyLine's binding, kept above the usage; 0 without a dependency.
local function ReadDependencyEndLine(Placement: Placement, DependencyLine: number): number
	if DependencyLine == 0 then
		return 0
	end

	local EndLine = Placement.Structure:GetStatementEndLine(Placement.Lines, DependencyLine)

	return math.min(EndLine, Placement.Context.Position.Line - 1)
end

-- The model of the block with the generated lines added as pending entries.
local function BuildModel(Placement: Placement): ImportModel.Model
	local Model = ImportModel.Build(Placement.Lines, Placement.BlockImports, Placement.Structure.DefinitionCatalog)

	ImportModel.AddPending(Model, Placement.ImportLine, Placement.Kind, Placement.Settings.Definitions)

	return Model
end

-- Replaces the block (and its managed comments) through the cursor with the rendered model.
local function BuildRenderEdit(Placement: Placement): TextEdit
	local ManagedStartLine = FindManagedBlockStart(Placement)
	local StartLine, Leading = ReadHeaderGap(Placement, ManagedStartLine)
	local Rendered = Renderer(Placement.Settings, BuildModel(Placement))
	local SuffixStartLine = if Placement.ImportEndLine > 0 then Placement.ImportEndLine + 1 else Placement.ImportStartLine
	local Suffix = BuildSourceText(Placement, SkipBlankLines(Placement, SuffixStartLine, Placement.Context.Position.Line))
	local TrailingBlankLines = 0

	for Line = Placement.ImportEndLine, ManagedStartLine, -1 do
		if not IsBlank(Placement.Lines[Line]) then
			break
		end

		TrailingBlankLines += 1
	end

	local Separator = if Placement.TrimTrailingBlanks or TrailingBlankLines == 0
		then "\n\n"
		else string.rep("\n", TrailingBlankLines + 1)

	if Suffix == "" and not HasTextAfterCursor(Placement) then
		return ReplaceToCursor(Placement.Context, StartLine, `{Leading}{Rendered}`)
	end

	return ReplaceToCursor(Placement.Context, StartLine, `{Leading}{Rendered}{Separator}{Suffix}`)
end

-- The line after the first group of Kind's block imports when a user comment splits them into groups, else nil.
-- Imports below a user's own comment (`-- Constants`) belong to that comment, so new ones stay in the first group.
local function FindFirstGroupEnd(Placement: Placement, Kind: Kind): number?
	local GroupEnd: number? = nil

	for _, Record in Placement.BlockImports do
		if Record.Kind ~= Kind then
			continue
		end

		local Line = Record.Position.x

		if GroupEnd then
			for Between = GroupEnd, Line - 1 do
				if IsUserComment(Placement, Between) then
					return GroupEnd
				end
			end
		end

		GroupEnd = Placement.Structure:GetStatementEndLine(Placement.Lines, Line) + 1
	end

	return nil
end

-- Ranked line inside the block: after imports of earlier sections, before later ones, modules in sort order.
-- Only the first group of the kind's imports counts when user comments split them (FindFirstGroupEnd).
local function FindRankedLine(Placement: Placement, Kind: Kind, Text: string): number
	local GroupEnd = FindFirstGroupEnd(Placement, Kind)
	local StartLine = Placement.Structure:GetImportInsertionLine(
		Kind,
		SettingsSnapshot.GetString(Placement.Settings, "SectionOrderPreset", "Default")
	)

	if GroupEnd then
		StartLine = math.min(StartLine, GroupEnd)
	end

	if Kind ~= "Module" then
		return StartLine
	end

	local ModulesByLine: {[string]: ImportModel.Entry} = {}

	for _, Entry in BuildModel(Placement).Modules do
		ModulesByLine[Entry.Line] = ModulesByLine[Entry.Line] or Entry
	end

	local Pending = ModulesByLine[Text]

	if not Pending then
		return StartLine
	end

	local Sort = SettingsSnapshot.GetString(Placement.Settings, "ModuleSort", "Descending")

	for _, Record in Placement.BlockImports do
		if Record.Kind == "Module" then
			local Line = Record.Position.x

			if GroupEnd and Line >= GroupEnd then
				break
			end

			local Entry = ModulesByLine[Placement.Lines[Line] or ""]

			if Entry and ImportModel.IsModuleBefore(Sort, Pending, Entry) then
				return Line
			end
		end
	end

	return StartLine
end

-- Moves Line below any block import statement that spans it, or above one that runs past the usage.
-- Records are ordered by line, so the first one at or below Line ends the walk.
local function SkipStatementTails(Placement: Placement, Line: number): number
	local CursorLine = Placement.Context.Position.Line
	local StartLine = Line

	for _, Record in Placement.BlockImports do
		local RecordLine = Record.Position.x

		if RecordLine >= StartLine then
			break
		end

		local EndLine = Placement.Structure:GetStatementEndLine(Placement.Lines, RecordLine)

		if EndLine >= StartLine then
			StartLine = if EndLine < CursorLine then EndLine + 1 else RecordLine
		end
	end

	return StartLine
end

-- The insertion line for generated lines of Kind: ranked inside the block, then held above the usage, below
-- DependencyEndLine, outside any statement and on a line that starts in code.
local function FindInsertionLine(Placement: Placement, Kind: Kind, Text: string, DependencyEndLine: number): number
	local Structure = Placement.Structure
	local CursorLine = Placement.Context.Position.Line
	local StartLine = FindRankedLine(Placement, Kind, Text)

	if StartLine > CursorLine then
		StartLine = if CursorLine < Placement.ImportStartLine then Structure:GetCodeStartLine() else CursorLine
	end

	StartLine = SkipStatementTails(Placement, math.max(StartLine, DependencyEndLine + 1))

	while StartLine < CursorLine and not Structure:IsCodeLine(StartLine) do
		StartLine += 1
	end

	return StartLine
end

-- Whether any block import of another kind starts at Line, so the insertion opens a section boundary.
local function StartsOtherSection(Placement: Placement, Kind: Kind, Line: number): boolean
	local Found = false

	local function Visit(Record: DocumentStructure.ImportRecord): boolean
		Found = Record.Position.x == Line and Record.Kind ~= Kind

		return Found
	end

	Placement.Structure:ForEachImports(nil, Visit)

	return Found
end

-- Whether the line above Line leads the section starting at Line: a blank line, a managed comment, or a
-- comment inside the block written directly above it.
local function IsSectionLead(Placement: Placement, Line: number): boolean
	local Lines = Placement.Lines
	local Above = Lines[Line - 1]

	if IsBlank(Above) or IsManagedComment(Placement.ManagedComments, Above) then
		return true
	end

	return Line - 1 > Placement.ImportStartLine and not IsBlank(Lines[Line]) and IsUserComment(Placement, Line - 1)
end

-- Places generated lines of one kind; before another section they go above that section's lead lines.
local function PlaceGroup(Placement: Placement, Kind: Kind, Text: string, DependencyEndLine: number): Group
	local Line = FindInsertionLine(Placement, Kind, Text, DependencyEndLine)
	local OpensSection = StartsOtherSection(Placement, Kind, Line)

	if OpensSection then
		while Line > 1 and IsSectionLead(Placement, Line) do
			Line -= 1
		end
	end

	return {
		Kind = Kind,
		Text = Text,
		Line = Line,
		OpensSection = OpensSection,
	}
end

-- Splits the generated lines into runs of one section each. The last run decides where the lines go; an earlier
-- run gets a group of its own only when its section comes strictly before, else it joins the group after it.
-- Each run is held below every binding read by it or a run before it, so the runs that join its group stay below theirs.
local function BuildGroups(Placement: Placement): {Group}
	local Structure = Placement.Structure
	local CursorLine = Placement.Context.Position.Line
	local Lines = string.split(Placement.ImportLine, "\n")
	local Runs: {{Kind: Kind, First: number, Last: number}} = {}

	for Index, Line in Lines do
		if IsBlank(Line) then
			continue
		end

		local Kind = ImportModel.ReadPendingKind(Line, Placement.Kind, Placement.Settings.Definitions)
		local Run = Runs[#Runs]

		if Run and Run.Kind == Kind then
			Run.Last = Index
		else
			Runs[#Runs + 1] = {Kind = Kind, First = if Run then Index else 1, Last = Index}
		end
	end

	if #Runs == 0 then
		return {PlaceGroup(Placement, Placement.Kind, Placement.ImportLine, Placement.DependencyEndLine)}
	end

	local LastRun = Runs[#Runs]
	local Groups = {PlaceGroup(Placement, LastRun.Kind, table.concat(Lines, "\n", LastRun.First, #Lines), Placement.DependencyEndLine)}
	local GroupFirst = LastRun.First

	for Index = #Runs - 1, 1, -1 do
		local Run = Runs[Index]
		local DependencyLine = FindDependencyLine(Structure, table.concat(Lines, "\n", 1, Run.Last), CursorLine)
		local Group = PlaceGroup(
			Placement,
			Run.Kind,
			table.concat(Lines, "\n", Run.First, Run.Last),
			ReadDependencyEndLine(Placement, DependencyLine)
		)

		if Group.Line < Groups[1].Line then
			table.insert(Groups, 1, Group)
		else
			Groups[1].Text = `{table.concat(Lines, "\n", Run.First, GroupFirst - 1)}\n{Groups[1].Text}`
		end

		GroupFirst = Run.First
	end

	return Groups
end

-- Whether the block holds an import of the kind (any kind when nil) starting at or after FromLine.
local function HasBlockImport(Placement: Placement, Kind: Kind?, FromLine: number): boolean
	for _, Record in Placement.BlockImports do
		if FromLine <= Record.Position.x and (Kind == nil or Record.Kind == Kind) then
			return true
		end
	end

	return false
end

-- One group with its section comments and blank-line padding matching the block, followed by the source lines
-- up to NextLine (the next group's line) or, for the last group, through the usage.
local function BuildGroupText(Placement: Placement, Group: Group, NextLine: number?): string
	local Settings = Placement.Settings
	local Lines = Placement.Lines
	local StartLine = Group.Line
	local EndLine = NextLine or Placement.Context.Position.Line
	local SectionPadding = SettingsSnapshot.GetBoolean(Settings, "SectionPadding", true)
	local HasKind = HasBlockImport(Placement, Group.Kind, Placement.ImportStartLine)
	local IsEndInsertion = not HasBlockImport(Placement, nil, StartLine)
	-- Lines added inside their own section, before a later import (or at the end of a group a user comment closes),
	-- keep the blank lines after them.
	local KeepsGap = HasKind and not Group.OpensSection and not IsEndInsertion
	local SourceStartLine = if KeepsGap then StartLine else SkipBlankLines(Placement, StartLine, EndLine)
	local SourceText: string
	local GeneratedLine = Group.Text
	local Leading = ""
	local Trailing = ""

	if NextLine then
		SourceText = if SourceStartLine < NextLine then `{table.concat(Lines, "\n", SourceStartLine, NextLine - 1)}\n` else ""
	else
		SourceText = BuildSourceText(Placement, SourceStartLine)
	end

	if not HasKind then
		local SectionComments = CompletionComments.GetLines(Settings, Group.Kind)

		if SectionComments then
			local Comments = table.concat(SectionComments, "\n")

				if not HasComments(Lines, Comments) then
				GeneratedLine = `{Comments}{if SectionPadding then "\n\n" else "\n"}{GeneratedLine}`
			end
		end
	end

	-- Section padding is skipped where a blank line already separates the insertion from its neighbour;
	-- a new section between two others is padded on both sides.
	if SectionPadding and Placement.ImportEndLine > 0 and (not HasKind or Group.OpensSection) then
		if IsEndInsertion and not (StartLine > 1 and IsBlank(Lines[StartLine - 1])) then
			Leading = "\n"
		elseif not IsEndInsertion then
			if not HasKind and StartLine > 1 and not IsBlank(Lines[StartLine - 1]) then
				Leading = "\n"
			end

			if not (SourceStartLine < EndLine and IsBlank(Lines[SourceStartLine])) then
				Trailing = "\n"
			end
		end
	end

	if IsEndInsertion and Placement.TrimTrailingBlanks and (NextLine or SourceText ~= "" or HasTextAfterCursor(Placement)) then
		Trailing = "\n"
	end

	if IsEndInsertion and not NextLine then
		local MainComment = CompletionComments.GetMain(Settings)

		if MainComment then
				if not HasComments(Lines, MainComment) then
				Trailing = `{Trailing}{MainComment}\n`
			end
		end
	end

	return `{Leading}{GeneratedLine}\n{Trailing}{SourceText}`
end

-- Inserts each group of generated lines at its own line, keeping the source between them.
local function BuildInsertEdit(Placement: Placement): TextEdit
	local Groups = BuildGroups(Placement)
	local Parts: {string} = {}

	for Index, Group in Groups do
		local Next = Groups[Index + 1]

		Parts[Index] = BuildGroupText(Placement, Group, if Next then Next.Line else nil)
	end

	return ReplaceToCursor(Placement.Context, Groups[1].Line, table.concat(Parts))
end

-- A binding the lines read is declared after the block, so they go right after its statement, indented like it
-- and without the block's padding.
local function BuildDependencyEdit(Placement: Placement, DependencyLine: number): TextEdit
	local Indent = string.match(Placement.Lines[DependencyLine] or "", "^%s*") or ""
	local Indented: {string} = {}
	local StartLine = Placement.DependencyEndLine + 1

	for Line in string.gmatch(Placement.ImportLine, "[^\n]+") do
		if not IsBlank(Line) then
			Indented[#Indented + 1] = `{Indent}{Line}`
		end
	end

	return ReplaceToCursor(Placement.Context, StartLine, `{table.concat(Indented, "\n")}\n{BuildSourceText(Placement, StartLine)}`)
end

-- Builds the edit that inserts ImportLine (declaring Kind imports) and completes the typed word as InsertText.
local function Build(Request: Request, Kind: Kind, ImportLine: string, InsertText: string): TextEdit
	local Settings = Request.Settings
	local Cache = Request.Cache
	local Context = Request.Context
	local Structure = Cache.Structure

	if not Structure then
		return EditPlan.BuildReplaceEdit(Context, InsertText)
	end

	local ImportStartLine, ImportEndLine = Structure:GetImportBounds()
	local DependencyLine = FindDependencyLine(Structure, ImportLine, Context.Position.Line)
	local BlockImports: {DocumentStructure.ImportRecord} = {}

	local function CollectBlockImport(Record: DocumentStructure.ImportRecord): boolean
		local Line = Record.Position.x

		if ImportStartLine <= Line and Line <= ImportEndLine then
			BlockImports[#BlockImports + 1] = Record
		end

		return Line > ImportEndLine
	end

	Structure:ForEachImports(nil, CollectBlockImport)

	local Placement = {
		Settings = Settings,
		Lines = Cache.Text.Lines,
		Structure = Structure,
		Context = Context,
		Kind = Kind,
		ImportLine = ImportLine,
		SourceInsertText = if SettingsSnapshot.GetBoolean(Settings, "KeepTypedText", true) then InsertText else "",
		ManagedComments = CompletionComments.BuildManagedSet(Settings),
		ImportStartLine = ImportStartLine,
		ImportEndLine = ImportEndLine,
		BlockImports = BlockImports,
		DependencyEndLine = 0,
		TrimTrailingBlanks = SettingsSnapshot.GetBoolean(Settings, "TrimImportTrailingBlanks", true),
	}
	local Edit: TextEdit

	Placement.DependencyEndLine = ReadDependencyEndLine(Placement, DependencyLine)

	if DependencyLine > ImportEndLine then
		Edit = BuildDependencyEdit(Placement, DependencyLine)
	elseif Context.Position.Line > ImportEndLine and (ImportEndLine == 0 or CanRenderBlock(Placement)) then
		Edit = BuildRenderEdit(Placement)
	else
		Edit = BuildInsertEdit(Placement)
	end

	return if IsSafe(Cache.Text, Structure, Edit, InsertText) then Edit else EditPlan.BuildReplaceEdit(Context, InsertText)
end

return Build
