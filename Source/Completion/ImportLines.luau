--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Writes the import lines for a Module or Reference candidate: the service, every instance on the
        way that is not bound yet, and the candidate itself, with the padding the settings ask for.

    Invariants:
        - A service or instance already bound at the usage line is reused instead of declared again.
        - An instance below a ModuleScript is reached through that module's own value, never declared.
        - A step whose name is taken or is no identifier is reached inline instead of declared.
]]

local ImportDeclarations = require("./ImportDeclarations")
local ImportSource = require("./ImportSource")

local ProjectCandidates = require("@Project/Candidates")
local DocumentStructure = require("@Documents/Structure")
local SettingsStore = require("@Settings/Store")
local SettingsSnapshot = require("@Settings/Snapshot")
local NamePolicy = require("@Shared/NamePolicy")

type Site = ImportDeclarations.Site
type Candidate = ProjectCandidates.Candidate

local function ReadReferenceGroup(Expression: string): string
	return string.match(Expression, "^([%a_][%w_]*)") or Expression
end

-- The root of the last reference declared in the import block above the usage line.
local function FindLastReferenceGroup(Site: Site): string?
	local Structure = Site.Cache.Structure

	if not Structure then
		return nil
	end

	local CursorLine = Site.CursorLine
	local ImportStartLine, ImportEndLine = Structure:GetImportBounds()
	local LastLine = 0
	local Group: string?

	local function Visit(Record: DocumentStructure.ImportRecord): boolean
		local Line = Record.Position.x

		if ImportStartLine <= Line and Line <= ImportEndLine and Line < CursorLine and LastLine < Line then
			local Expression = select(2, DocumentStructure.ReadDeclaration(Site.Cache.Text.Lines[Line] or ""))

			if Expression then
				LastLine = Line
				Group = ReadReferenceGroup(Expression)
			end
		end

		return false
	end

	Structure:ForEachImports("Reference", Visit)

	return Group
end

-- The cased local name for a step: the instance's custom name attribute, else its name; nil when neither is an identifier.
local function ReadStepName(Settings: SettingsStore.Store, Object: Instance?, Name: string, Mode: NamePolicy.CaseMode): string?
	if Object then
		local AttributeName = SettingsSnapshot.GetOptionalString(Settings, "CustomNameAttribute")

		if AttributeName then
			local Attribute = Object:GetAttribute(AttributeName)

			if type(Attribute) == "string" and Attribute ~= "" then
				local Alias = NamePolicy.ToImportAlias(Attribute, Mode)

				if Alias then
					return Alias
				end
			end
		end
	end

	return NamePolicy.ToImportAlias(Name, Mode)
end

-- Appends a declaration for every step of the path that is not bound yet and returns the expression
-- that reaches the end of the walk together with how many declarations were added.
-- A module walk stops before the module itself; a reference walk declares the candidate as its last step.
local function AddStepLines(
	Site: Site,
	Candidate: Candidate,
	Access: ImportSource.Access,
	ServiceName: string,
	ServiceLocal: string,
	Lines: {string}
): (string, number)
	local Settings = Site.Settings
	local Options = Site.Options
	local Path = Access.Path
	local IsModule = Candidate.Kind == "Module"
	local HasServiceLine = #Lines > 0
	local InstanceCase = ImportDeclarations.ReadCaseMode(Settings, "InstanceCase")
	local SectionPadding = SettingsSnapshot.GetBoolean(Settings, "SectionPadding", true)
	local InstancePadding = SettingsSnapshot.GetBoolean(Settings, "InstancePadding", true)
	local UsedNames = {
		[ServiceLocal] = true,
		[Candidate.ImportName] = true,
	}
	local Expression = ServiceLocal
	local Canonical = ImportSource.BuildRootExpression(Options, ServiceName)
	local Declared = 0
	local InsideModule = false
	local PreviousGroup = if IsModule then nil else FindLastReferenceGroup(Site)

	for Index = 2, if IsModule then #Path - 1 else #Path do
		local IsLast = Index == #Path
		local Object = Access.Objects[Index]
		local Child = ImportSource.BuildStep(Options, Expression, Path, Index)

		Canonical = ImportSource.BuildStep(Options, Canonical, Path, Index)

		if IsModule and (InsideModule or (Object and Object:IsA("ModuleScript"))) then
			Expression = Child
			InsideModule = true

			continue
		end

		if not IsLast then
			local ExistingAlias = ImportDeclarations.FindVisibleReferenceAlias(Site, Canonical)

			if ExistingAlias then
				Expression = ExistingAlias
				UsedNames[ExistingAlias] = true

				continue
			end
		end

		local LocalName = if IsLast then Candidate.ImportName else ReadStepName(Settings, Object, Path[Index], InstanceCase)

		if not LocalName or (not IsLast and (UsedNames[LocalName] or ImportDeclarations.IsNameTaken(Site, LocalName))) then
			Expression = Child

			continue
		end

		local Group = ReadReferenceGroup(Child)

		if Declared == 0 and HasServiceLine and SectionPadding then
			Lines[#Lines + 1] = ""
		elseif InstancePadding and (if IsModule then Declared > 0 else PreviousGroup ~= nil and PreviousGroup ~= Group) then
			Lines[#Lines + 1] = ""
		end

		Lines[#Lines + 1] = ImportDeclarations.BuildDeclaration(Site.Settings, "Instance", LocalName, Child, ImportSource.ReadClassName(Access, Index))
		UsedNames[LocalName] = true
		Declared += 1
		Expression = LocalName
		PreviousGroup = Group
	end

	return Expression, Declared
end

local function BuildReferenceLines(Site: Site, Candidate: Candidate): string
	local Access = ImportSource.ReadAccess(Site.Options, Candidate)
	local ServiceName = Access.Path[1]

	if not ServiceName then
		local TypeName = if Candidate.Object then Candidate.Object.ClassName else nil

		return ImportDeclarations.BuildDeclaration(Site.Settings, "Instance", Candidate.ImportName, "game", TypeName)
	end

	local ServiceLocal, ServiceLine = ImportDeclarations.BuildServiceImport(Site, ServiceName)
	local Lines: {string} = {}

	if ServiceLine then
		Lines[1] = ServiceLine
	end

	AddStepLines(Site, Candidate, Access, ServiceName, ServiceLocal, Lines)

	return table.concat(Lines, "\n")
end

local function BuildModuleLines(Site: Site, Candidate: Candidate): string
	local Settings = Site.Settings
	local Options = Site.Options
	local Access = ImportSource.ReadAccess(Options, Candidate)
	local Path = Access.Path
	local ServiceName = Path[1]

	if not ServiceName then
		return ImportDeclarations.BuildRequireDeclaration(Site, Candidate.ImportName, "game")
	end

	local ServiceLocal, ServiceLine = ImportDeclarations.BuildServiceImport(Site, ServiceName)
	local Lines: {string} = {}
	local Expression: string
	local Declared = 0

	if ServiceLine then
		Lines[1] = ServiceLine
	end

	if SettingsSnapshot.GetBoolean(Settings, "ModuleNested", false)
		or SettingsSnapshot.GetString(Settings, "SectionOrderPreset", "Default") == "Modules Early"
	then
		Expression = ImportSource.BuildPathExpression(Options, Path, ServiceLocal)
	else
		Expression, Declared = AddStepLines(Site, Candidate, Access, ServiceName, ServiceLocal, Lines)
		Expression = ImportSource.BuildStep(Options, Expression, Path, #Path)
	end

	if (ServiceLine or Declared > 0) and SettingsSnapshot.GetBoolean(Settings, "SectionPadding", true) then
		Lines[#Lines + 1] = ""
	end

	Lines[#Lines + 1] = ImportDeclarations.BuildRequireDeclaration(Site, Candidate.ImportName, Expression)

	return table.concat(Lines, "\n")
end

-- The import lines for a candidate, or nil when its kind is not imported through lines.
-- A module with a RequireSource is a single require line; otherwise it is imported through its instance path.
local function Build(Site: Site, Candidate: Candidate, RequireSource: string?): string?
	if Candidate.Kind == "Module" then
		if RequireSource then
			return ImportDeclarations.BuildRequireDeclaration(Site, Candidate.ImportName, RequireSource)
		end

		return BuildModuleLines(Site, Candidate)
	elseif Candidate.Kind == "Reference" then
		return BuildReferenceLines(Site, Candidate)
	end

	return nil
end

return Build
