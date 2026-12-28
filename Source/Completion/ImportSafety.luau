--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Decides whether an import edit keeps the document's meaning, by applying it to copies of the document's
        text and structure. Does not plan or change edits.

    Invariants:
        An edit is safe only when, in the edited document,
        - the leading `--!` directives are the ones before the edit;
        - the imported name is bound at the usage line, or the usage line declares it;
        - no new line declares a name the cursor line could already read;
        - no new line reads a binding that is declared only below it but visible at the usage line.
]]

local EditPlan = require("./EditPlan")

local Buffer = require("@Documents/Buffer")
local NarrowChange = require("@Documents/NarrowChange")
local DocumentStructure = require("@Documents/Structure")

type TextEdit = EditPlan.TextEdit

-- `--!` directive lines that come before the first line of code.
local function ReadLeadingDirectives(Lines: {string}, Structure: DocumentStructure.Index): string
	local Directives: {string} = {}

	for Line = 1, Structure:GetCodeStartLine() - 1 do
		local Text = Lines[Line] or ""

		if Structure:IsCodeLine(Line) and string.find(Text, "^%-%-!") then
			Directives[#Directives + 1] = Text
		end
	end

	return table.concat(Directives, "\n")
end

-- The edited document's text and structure, from copies that take the lines the edit alters; the structure follows
-- them like the registry's, rebuilt when that update fails.
local function ApplyEdit(Text: Buffer.Text, Structure: DocumentStructure.Index, Edit: TextEdit): (Buffer.Text, DocumentStructure.Index)
	local NextText = Text:Fork()
	local Next: DocumentStructure.Index? = Structure:Fork()

	for _, Change in NarrowChange(Text.Lines, {["range"] = Edit.replace, ["text"] = Edit.newText}) do
		local OldLineCount = #NextText.Lines
		local OldLineText = NextText.Lines[Change.range.start.line] or ""

		NextText:ApplyChange(Change)

		if Next and not pcall(Next.ApplyChange, Next, NextText, Change, OldLineCount, OldLineText) then
			Next = nil
		end
	end

	return NextText, Next or DocumentStructure.Build(NextText, Structure.DefinitionCatalog)
end

-- Whether Edit, which completes the typed word as Name, is safe on the document with this Text and Structure.
local function IsSafe(Text: Buffer.Text, Structure: DocumentStructure.Index, Edit: TextEdit, Name: string): boolean
	local Lines = Text.Lines
	local NextText, Next = ApplyEdit(Text, Structure, Edit)
	local NextLines = NextText.Lines
	local StartLine = Edit.replace.start.line
	local CursorLine = Edit.replace["end"].line
	-- The edit replaced lines StartLine to CursorLine, so the usage line moved by the change in line count.
	local Shift = #NextLines - #Lines
	local UsageLine = CursorLine + Shift

	if ReadLeadingDirectives(Lines, Structure) ~= ReadLeadingDirectives(NextLines, Next) then
		return false
	end

	-- With the typed word dropped, the usage line may be the declaration itself.
	if not Next:HasVisibleBinding(Name, UsageLine) and DocumentStructure.ReadDeclaration(NextLines[UsageLine] or "") ~= Name then
		return false
	end

	-- New lines are the lines above the usage line whose text no replaced line had. A line kept in place, or moved
	-- by Shift, is a replaced line; the rest are checked against all replaced lines in one pass.
	local NewTexts: {[string]: boolean} = {}
	local NewLineNumbers: {number} = {}

	for Line = StartLine, UsageLine - 1 do
		local LineText = NextLines[Line] or ""

		if (Line > CursorLine or LineText ~= (Lines[Line] or ""))
			and (Line - Shift < StartLine or LineText ~= (Lines[Line - Shift] or ""))
		then
			NewTexts[LineText] = true
			NewLineNumbers[#NewLineNumbers + 1] = Line
		end
	end

	if #NewLineNumbers == 0 then
		return true
	end

	for Line = StartLine, CursorLine do
		NewTexts[Lines[Line] or ""] = nil
	end

	for _, Line in NewLineNumbers do
		local LineText = NextLines[Line] or ""

		if not NewTexts[LineText] then
			continue
		end

		local Declared = DocumentStructure.ReadDeclaration(LineText)

		if Declared then
			if Structure:HasVisibleBinding(Declared, CursorLine) then
				return false
			end
		end

		for Used in DocumentStructure.ReadValueNames(LineText) do
			if not Next:HasVisibleBinding(Used, Line) and Next:HasVisibleBinding(Used, UsageLine) then
				return false
			end
		end
	end

	return true
end

return IsSafe
