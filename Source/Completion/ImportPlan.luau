--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Builds the text edit that completes a selected candidate, service or definition, importing it when needed,
        and decides whether a candidate is already imported. Does not perform the final ScriptDocument write.

    Invariants:
        - Existing imports are reused when identities match.
        - The edit contains only changes required by the selected candidate and settings.
]]

local CompletionContext = require("./Context")
local DefinitionLines = require("./DefinitionLines")
local EditPlan = require("./EditPlan")
local ImportDeclarations = require("./ImportDeclarations")
local ImportEdit = require("./ImportEdit")
local ImportLines = require("./ImportLines")
local ImportSource = require("./ImportSource")

local ConfigAliases = require("@Project/ConfigAliases")
local ProjectCandidates = require("@Project/Candidates")
local DocumentRegistry = require("@Documents/Registry")
local DocumentStructure = require("@Documents/Structure")
local SettingsStore = require("@Settings/Store")
local ScriptContext = require("@Shared/ScriptContext")

type TextEdit = EditPlan.TextEdit
type Site = ImportDeclarations.Site

type CandidateEditRequest = {
	Settings: SettingsStore.Store,
	Cache: DocumentRegistry.Cache,
	Context: CompletionContext.Result,
	Candidate: ProjectCandidates.Candidate,
}

type ServiceEditRequest = {
	Settings: SettingsStore.Store,
	Cache: DocumentRegistry.Cache,
	Context: CompletionContext.Result,
	ServiceName: string,
	LocalName: string?,
}

local function ReadSite(Request: {Settings: SettingsStore.Store, Cache: DocumentRegistry.Cache, Context: CompletionContext.Result}): Site
	return {
		Settings = Request.Settings,
		Options = CompletionContext.BuildSourceOptions(Request.Settings, ScriptContext.Read(Request.Cache.Script)),
		Cache = Request.Cache,
		CursorLine = Request.Context.Position.Line,
	}
end

local function BuildDefinitionEdit(Request: CandidateEditRequest): TextEdit
	local Context = Request.Context
	local Candidate = Request.Candidate
	local Site = ReadSite(Request)

	if ImportDeclarations.HasVisibleBinding(Site, Candidate.ImportName) then
		return EditPlan.BuildReplaceEdit(Context, Candidate.ImportName)
	end

	local Lines, LocalName = DefinitionLines(Site, Candidate.Name, Candidate.ImportName)

	if #Lines == 0 then
		return EditPlan.BuildReplaceEdit(Context, LocalName)
	end

	return ImportEdit(Request, "Definition", table.concat(Lines, "\n"), LocalName)
end

local function HasVisibleCandidate(
	Cache: DocumentRegistry.Cache,
	Context: CompletionContext.Result,
	Candidate: ProjectCandidates.Candidate,
	HasVisibleKind: boolean?
): boolean
	local Structure = Cache.Structure

	if not Structure then
		return false
	end

	local CursorLine = Context.Position.Line

	if Structure:HasVisibleBinding(Candidate.ImportName, CursorLine) then
		return true
	end

	if (if HasVisibleKind == nil then Structure:HasVisibleImportKind(Candidate.Kind, CursorLine) else HasVisibleKind) then
		local Identity = ImportSource.BuildCandidateIdentity(Context.SourceOptions, Context.RequireAliases, Cache.Script, Candidate)

		return Identity ~= nil and Structure:GetVisibleImportByIdentity(Identity, CursorLine) ~= nil
	end

	return false
end

-- The import whose binding is visible at the usage line and already binds what importing the candidate would write.
local function FindExistingImport(Site: Site, Candidate: ProjectCandidates.Candidate, RequireSource: string?): DocumentStructure.ImportRecord?
	local Structure = Site.Cache.Structure
	local Source = ImportSource.BuildCandidateSource(Site.Options, Candidate, RequireSource)

	if not Structure or not Source then
		return nil
	end

	local Existing = Structure:GetVisibleImportByIdentity(DocumentStructure.GetSourceIdentity(Candidate.Kind, Source), Site.CursorLine)

	return if Existing and Structure:GetVisibleBindingLine(Existing.Name, Site.CursorLine) == Existing.Position.x then Existing else nil
end

local function BuildCandidateEdit(Request: CandidateEditRequest): TextEdit
	local Context = Request.Context
	local Candidate = Request.Candidate
	local Site = ReadSite(Request)
	local Options = Site.Options

	if Candidate.Kind == "Reference" and Context.ReferenceInlineDeclaration then
		local Path = ImportSource.ReadAccess(Options, Candidate).Path
		local Root = if #Path > 0 then ImportDeclarations.FindVisibleServiceAlias(Site, Path[1]) else nil
		local TypeName = if Candidate.Object then Candidate.Object.ClassName else nil
		local Declaration = ImportDeclarations.BuildDeclaration(
			Site.Settings,
			"Instance",
			Candidate.ImportName,
			ImportSource.BuildPathExpression(Options, Path, Root),
			TypeName
		)

		return EditPlan.BuildReplaceEdit(Context, Declaration)
	end

	if ImportDeclarations.HasVisibleBinding(Site, Candidate.ImportName) then
		return EditPlan.BuildReplaceEdit(Context, Candidate.ImportName)
	end

	local Script = Request.Cache.Script
	local Aliases = if Options.ConfigAliasRequires and Script then ConfigAliases.Read(Script) else nil
	local RequireSource = ImportSource.BuildRequireSource(Options, Aliases, Script, Candidate)
	local Existing = FindExistingImport(Site, Candidate, RequireSource)

	if Existing then
		return EditPlan.BuildReplaceEdit(Context, Existing.Name)
	end

	local ImportLine = ImportLines(Site, Candidate, RequireSource)

	if not ImportLine then
		return EditPlan.BuildReplaceEdit(Context, Candidate.ImportName)
	end

	return ImportEdit(Request, Candidate.Kind, ImportLine, Candidate.ImportName)
end

local function BuildServiceEdit(Request: ServiceEditRequest): TextEdit
	local Context = Request.Context
	local ServiceName = Request.ServiceName
	local Alias = Request.LocalName or ServiceName
	local Site = ReadSite(Request)
	local Expression = ImportSource.BuildServiceExpression(Site.Options, ServiceName)

	if Context.ServiceInline then
		return EditPlan.BuildReplaceEdit(Context, Expression)
	end

	local Declaration = ImportDeclarations.BuildDeclaration(Site.Settings, "Service", Alias, Expression, ServiceName)

	if Context.ServiceInlineDeclaration then
		return EditPlan.BuildReplaceEdit(Context, Declaration)
	end

	local ExistingAlias = ImportDeclarations.FindVisibleServiceAlias(Site, ServiceName)

	if ExistingAlias then
		return EditPlan.BuildReplaceEdit(Context, ExistingAlias)
	elseif ImportDeclarations.IsNameTaken(Site, Alias) then
		return EditPlan.BuildReplaceEdit(Context, Expression)
	end

	return ImportEdit(Request, "Service", Declaration, Alias)
end

return {
	BuildCandidateEdit = BuildCandidateEdit,
	BuildDefinitionEdit = BuildDefinitionEdit,
	BuildServiceEdit = BuildServiceEdit,
	HasVisibleCandidate = HasVisibleCandidate,
}
