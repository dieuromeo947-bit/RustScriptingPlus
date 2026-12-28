--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Reads project indexing options from settings and builds candidates for modules, references,
        and definitions, either for whole roots or for a single changed object.
        Does not inspect cursor text or produce Roblox completion items.

    Design Notes:
        Whole-root builds sort with SortCandidates, which reproduces Comparator's order but compares distinct
        import names with the native string order; a Lua comparator call per comparison dominated large builds.
        Any change to one ordering must be made to the other.
]]

local ProjectCandidates = require("./Candidates")
local ReferenceTree = require("./ReferenceTree")

local NamePolicy = require("@Shared/NamePolicy")
local ScriptContext = require("@Shared/ScriptContext")
local SettingsDefinitions = require("@Settings/Definitions")
local SettingsStore = require("@Settings/Store")
local SettingsSnapshot = require("@Settings/Snapshot")

export type Options = {
	ModuleCase: NamePolicy.CaseMode,
	ReferenceCase: NamePolicy.CaseMode,
	DefinitionCase: NamePolicy.CaseMode,
	SkipFolders: boolean,
	ObjectOptions: ProjectCandidates.ObjectOptions,
	ModuleSort: string,
	ReferenceSort: string,
	ActiveScript: LuaSourceContainer?,
	DefinitionCatalog: SettingsDefinitions.Catalog,
}

-- Candidates with the same import name order by depth, so a module comes before copies nested in other modules, then
-- by identity, and siblings sharing one by serial.
local function IsSameNameBefore(Left: ProjectCandidates.Candidate, Right: ProjectCandidates.Candidate): boolean
	if #Left.Path ~= #Right.Path then
		return #Left.Path < #Right.Path
	end

	return if Left.Identity == Right.Identity then Left.Serial < Right.Serial else Left.Identity < Right.Identity
end

local function IsBeforeAlphabetical(Left: ProjectCandidates.Candidate, Right: ProjectCandidates.Candidate): boolean
	local LeftName = Left.ImportName
	local RightName = Right.ImportName

	return if LeftName == RightName then IsSameNameBefore(Left, Right) else LeftName < RightName
end

local function IsBeforeAscending(Left: ProjectCandidates.Candidate, Right: ProjectCandidates.Candidate): boolean
	local LeftName = Left.ImportName
	local RightName = Right.ImportName

	if LeftName == RightName then
		return IsSameNameBefore(Left, Right)
	elseif #LeftName ~= #RightName then
		return #LeftName < #RightName
	end

	return LeftName < RightName
end

local function IsBeforeDescending(Left: ProjectCandidates.Candidate, Right: ProjectCandidates.Candidate): boolean
	local LeftName = Left.ImportName
	local RightName = Right.ImportName

	if LeftName == RightName then
		return IsSameNameBefore(Left, Right)
	elseif #LeftName ~= #RightName then
		return #LeftName > #RightName
	end

	return LeftName < RightName
end

-- Returns the total order a sort setting names; unknown settings sort alphabetically.
local function Comparator(SortOrder: string): (ProjectCandidates.Candidate, ProjectCandidates.Candidate) -> boolean
	return if SortOrder == "Ascending"
		then IsBeforeAscending
		elseif SortOrder == "Descending" then IsBeforeDescending
		else IsBeforeAlphabetical
end

-- Sorts the candidates in place into Comparator(SortOrder)'s order.
local function SortCandidates(Candidates: {ProjectCandidates.Candidate}, SortOrder: string)
	local FirstByName: {[string]: ProjectCandidates.Candidate} = {}
	-- Every candidate of an import name that more than one candidate has.
	local GroupByName: {[string]: {ProjectCandidates.Candidate}} = {}
	local Names = table.create(#Candidates) :: {string}

	for _, Candidate in Candidates do
		local Name = Candidate.ImportName
		local First = FirstByName[Name]
		local Group = GroupByName[Name]

		if not First then
			FirstByName[Name] = Candidate
			Names[#Names + 1] = Name
		elseif Group then
			Group[#Group + 1] = Candidate
		else
			GroupByName[Name] = {First, Candidate}
		end
	end

	table.sort(Names)

	if SortOrder == "Ascending" or SortOrder == "Descending" then
		-- Distributing the alphabetical names by length keeps them alphabetical within each length.
		local ByLength: {[number]: {string}} = {}
		local MaxLength = 0

		for _, Name in Names do
			local Length = #Name
			local Bucket = ByLength[Length]

			if Bucket then
				Bucket[#Bucket + 1] = Name
			else
				ByLength[Length] = {Name}
				MaxLength = math.max(MaxLength, Length)
			end
		end

		local Ordered = table.create(#Names) :: {string}
		local Ascending = SortOrder == "Ascending"

		for Offset = 0, MaxLength - 1 do
			local Bucket = ByLength[if Ascending then Offset + 1 else MaxLength - Offset]

			if Bucket then
				table.move(Bucket, 1, #Bucket, #Ordered + 1, Ordered)
			end
		end

		Names = Ordered
	end

	local Count = 0

	for _, Name in Names do
		local Group = GroupByName[Name]

		if Group then
			table.sort(Group, IsSameNameBefore)
			table.move(Group, 1, #Group, Count + 1, Candidates)
			Count += #Group
		else
			Count += 1
			Candidates[Count] = FirstByName[Name]
		end
	end
end

local function ReadOptions(Settings: SettingsStore.Store, ActiveScript: LuaSourceContainer?): Options
	return {
		ModuleCase = NamePolicy.NormalizeCaseMode(SettingsSnapshot.GetString(Settings, "ModuleCase", "Automatic")),
		ReferenceCase = NamePolicy.NormalizeCaseMode(SettingsSnapshot.GetString(Settings, "InstanceCase", "Automatic")),
		DefinitionCase = NamePolicy.NormalizeCaseMode(SettingsSnapshot.GetString(Settings, "DefinitionCase", "Automatic")),
		SkipFolders = SettingsSnapshot.GetBoolean(Settings, "SkipFolders", false),
		ObjectOptions = {
			NoImportTag = SettingsSnapshot.GetOptionalString(Settings, "NoImportTag") or "",
			CustomNameAttribute = SettingsSnapshot.GetOptionalString(Settings, "CustomNameAttribute") or "",
			AllowedCache = {},
			PathCache = {},
		},
		ModuleSort = SettingsSnapshot.GetString(Settings, "ModuleSort", "Descending"),
		ReferenceSort = SettingsSnapshot.GetString(Settings, "InstanceSort", "Descending"),
		ActiveScript = ActiveScript,
		DefinitionCatalog = Settings.Definitions,
	}
end

-- Builds the candidate for an object that is not a ModuleScript and lies on a reference path.
local function BuildReferenceCandidateOnPath(Object: Instance, Options: Options): ProjectCandidates.Candidate?
	if Object == Options.ActiveScript or (Options.SkipFolders and ReferenceTree.IsContainer(Object)) then
		return nil
	end

	return ProjectCandidates.FromReference(Object, Options.ReferenceCase, Options.ObjectOptions)
end

local function BuildModuleCandidate(Object: Instance, Options: Options): ProjectCandidates.Candidate?
	if not Object:IsA("ModuleScript") or Object == Options.ActiveScript then
		return nil
	end

	return ProjectCandidates.FromModule(Object, Options.ModuleCase, Options.ObjectOptions)
end

local function BuildReferenceCandidate(Object: Instance, Options: Options, Root: Instance): ProjectCandidates.Candidate?
	if Object:IsA("ModuleScript") or not ReferenceTree.IsReferencePath(Root, Object) then
		return nil
	end

	return BuildReferenceCandidateOnPath(Object, Options)
end

local function BuildModules(Roots: {Instance}, Options: Options): {ProjectCandidates.Candidate}
	local Output: {ProjectCandidates.Candidate} = {}

	for _, Root in Roots do
		for _, Object in Root:QueryDescendants("ModuleScript") do
			if Object == Options.ActiveScript then
				continue
			end

			local Candidate = ProjectCandidates.FromModule(Object, Options.ModuleCase, Options.ObjectOptions)

			if Candidate then
				Output[#Output + 1] = Candidate
			end
		end
	end

	SortCandidates(Output, Options.ModuleSort)

	return Output
end

local function BuildReferences(Roots: {Instance}, Options: Options): {ProjectCandidates.Candidate}
	local Output: {ProjectCandidates.Candidate} = {}
	local Objects: {Instance} = {}

	for _, Root in Roots do
		ReferenceTree.Collect(Root, Objects)
	end

	for _, Object in Objects do
		local Candidate = BuildReferenceCandidateOnPath(Object, Options)

		if Candidate then
			Output[#Output + 1] = Candidate
		end
	end

	SortCandidates(Output, Options.ReferenceSort)

	return Output
end

local function BuildDefinitions(Options: Options): {ProjectCandidates.Candidate}
	local Output: {ProjectCandidates.Candidate} = {}
	local Mode = Options.DefinitionCase

	for _, Definition in Options.DefinitionCatalog.Usable do
		local Context = Definition.Context
		local Flags = bit32.bor(
			if Context.Client then ScriptContext.DefinitionFlags.Client else 0,
			if Context.Server then ScriptContext.DefinitionFlags.Server else 0,
			if Context.Plugin then ScriptContext.DefinitionFlags.Plugin else 0
		)

		local Candidate = ProjectCandidates.FromDefinition(Definition.Name, Mode, Flags)

		if Candidate then
			Candidate.Detail = Definition.Detail
			Output[#Output + 1] = Candidate
		end

		for _, Alias in Definition.Aliases do
			local AliasCandidate = ProjectCandidates.FromDefinition(Definition.Name, Mode, Flags, Alias)

			if AliasCandidate then
				AliasCandidate.Detail = Definition.Detail
				Output[#Output + 1] = AliasCandidate
			end
		end
	end

	return Output
end

return {
	BuildDefinitions = BuildDefinitions,
	BuildModuleCandidate = BuildModuleCandidate,
	BuildReferenceCandidate = BuildReferenceCandidate,
	BuildModules = BuildModules,
	BuildReferences = BuildReferences,
	Comparator = Comparator,
	ReadOptions = ReadOptions,
}
