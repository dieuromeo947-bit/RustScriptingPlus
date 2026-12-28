--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Renders an import model into the import block text.
        Sections follow the configured preset, moved only as far as needed so every import
        is declared before an import that uses it.
]]

local CompletionComments = require("./Comments")
local ImportModel = require("./ImportModel")
local DocumentStructure = require("@Documents/Structure")
local SettingsStore = require("@Settings/Store")
local SettingsSnapshot = require("@Settings/Snapshot")

local Presets = {
	["Definitions Early"] = {"Service", "Definition", "Reference", "Module"},
	["References Early"] = {"Service", "Reference", "Definition", "Module"},
	["Modules Early"] = {"Service", "Module", "Reference", "Definition"},
	["Default"] = {"Service", "Reference", "Module", "Definition"},
}

-- References under these services come first, in this order.
local RootRanks = {
	["replicatedstorage"] = 1,
	["serverstorage"] = 2,
}

local UnrankedRoot = 1000
local RootDepth = 2

type Entry = ImportModel.Entry
type Model = ImportModel.Model
type Kind = ImportModel.Kind

local function ReadSort(Settings: SettingsStore.Store, Kind: Kind): string
	if Kind == "Service" then
		return SettingsSnapshot.GetString(Settings, "ServiceSort", "Descending")
	elseif Kind == "Reference" then
		return SettingsSnapshot.GetString(Settings, "InstanceSort", "Descending")
	elseif Kind == "Module" then
		return SettingsSnapshot.GetString(Settings, "ModuleSort", "Descending")
	end

	return "Ascending"
end

local function GetReferenceRootRank(Group: string): number
	return RootRanks[string.lower((string.gsub(Group, "_", "")))] or UnrankedRoot
end

-- A reference under a root service sits at the root depth; any other sits one below the entry named by its group.
local function FindReferenceDepth(
	Entry: Entry,
	EntriesByName: {[string]: Entry},
	Depths: {[Entry]: number},
	Visiting: {[Entry]: boolean}
): number
	local ExistingDepth = Depths[Entry]

	if ExistingDepth then
		return ExistingDepth
	elseif Visiting[Entry] then
		return Entry.Order
	end

	Visiting[Entry] = true

	local Group = Entry.Group or ""
	local Depth = Entry.Order
	local Parent = EntriesByName[Group]

	if GetReferenceRootRank(Group) ~= UnrankedRoot then
		Depth = RootDepth
	elseif Parent then
		Depth = FindReferenceDepth(Parent, EntriesByName, Depths, Visiting) + 1
	end

	Visiting[Entry] = nil
	Depths[Entry] = Depth

	return Depth
end

-- Ranks references within their depth: root services first, then by the rank of the parent each hangs under.
local function BuildReferenceRanks(Sort: string, Entries: {Entry}): ({[Entry]: number}, {[Entry]: number})
	local Ranks: {[Entry]: number} = {}
	local Depths: {[Entry]: number} = {}
	local EntriesByName: {[string]: Entry} = {}
	local EntriesByDepth: {[number]: {Entry}} = {}
	local MaxDepth = 0

	for _, Entry in Entries do
		EntriesByName[Entry.Name] = Entry
	end

	for _, Entry in Entries do
		local Depth = FindReferenceDepth(Entry, EntriesByName, Depths, {})
		local DepthEntries = EntriesByDepth[Depth] or {}

		DepthEntries[#DepthEntries + 1] = Entry
		EntriesByDepth[Depth] = DepthEntries
		MaxDepth = math.max(MaxDepth, Depth)
	end

	local ParentRanks: {[string]: number} = {}

	for Depth = 1, MaxDepth do
		local DepthEntries = EntriesByDepth[Depth]

		if not DepthEntries then
			table.clear(ParentRanks)

			continue
		end

		local function ReadRank(Group: string): number
			return if Depth <= RootDepth then GetReferenceRootRank(Group) else ParentRanks[Group] or UnrankedRoot
		end

		table.sort(DepthEntries, function(Left: Entry, Right: Entry): boolean
			local LeftGroup = Left.Group or ""
			local RightGroup = Right.Group or ""
			local LeftRank = ReadRank(LeftGroup)
			local RightRank = ReadRank(RightGroup)

			if LeftRank ~= RightRank then
				return LeftRank < RightRank
			elseif LeftGroup ~= RightGroup then
				return LeftGroup < RightGroup
			end

			return ImportModel.IsNameBefore(Sort, Left, Right)
		end)

		local NextParentRanks: {[string]: number} = {}

		for Index, Entry in DepthEntries do
			Ranks[Entry] = Index
			NextParentRanks[Entry.Name] = Index
		end

		ParentRanks = NextParentRanks
	end

	return Ranks, Depths
end

local function SortReferences(Sort: string, Section: {Entry})
	local Ranks, Depths = BuildReferenceRanks(Sort, Section)

	table.sort(Section, function(Left: Entry, Right: Entry): boolean
		local LeftDepth = Depths[Left] or Left.Order
		local RightDepth = Depths[Right] or Right.Order

		if LeftDepth ~= RightDepth then
			return LeftDepth < RightDepth
		end

		local LeftRank = Ranks[Left] or UnrankedRoot
		local RightRank = Ranks[Right] or UnrankedRoot

		if LeftRank ~= RightRank then
			return LeftRank < RightRank
		end

		return ImportModel.IsNameBefore(Sort, Left, Right)
	end)
end

local function SortSection(Settings: SettingsStore.Store, Kind: Kind, Section: {Entry})
	local Sort = ReadSort(Settings, Kind)

	if Kind == "Reference" then
		SortReferences(Sort, Section)
	elseif Kind == "Module" then
		table.sort(Section, function(Left: Entry, Right: Entry): boolean
			return ImportModel.IsModuleBefore(Sort, Left, Right)
		end)
	elseif Kind == "Definition" then
		table.sort(Section, function(Left: Entry, Right: Entry): boolean
			-- Entry orders come from the definition catalog.
			return if Left.Order ~= Right.Order then Left.Order < Right.Order else ImportModel.IsNameBefore(Sort, Left, Right)
		end)
	else
		table.sort(Section, function(Left: Entry, Right: Entry): boolean
			return ImportModel.IsNameBefore(Sort, Left, Right)
		end)
	end
end

local function ShouldPadBetween(
	Kind: Kind,
	ModulePadding: boolean,
	ReferencePadding: boolean,
	Previous: Entry,
	Current: Entry
): boolean
	if Kind == "Definition" then
		return Current.Order ~= Previous.Order + 1
	elseif Kind == "Module" then
		return ModulePadding and Previous.Group ~= Current.Group
	elseif Kind == "Reference" then
		return ReferencePadding and Previous.Group ~= Current.Group
	end

	return false
end

-- Names an entry reads: identifiers in its value outside strings, excluding member names.
local function ReadUsedNames(Entry: Entry): {[string]: boolean}
	local Used = DocumentStructure.ReadValueNames(Entry.Line)

	Used[Entry.Name] = nil

	return Used
end

-- Keeps the preset order but places a section after every other section it reads from.
-- Sections that read from each other keep their preset order; HoistDependencies resolves them.
local function OrderKinds(Preset: {Kind}, Model: Model, EntriesByName: {[string]: Entry}): {Kind}
	local DependsOn: {[Kind]: {[Kind]: boolean}} = {}

	for _, Kind in Preset do
		local Dependencies: {[Kind]: boolean} = {}

		for _, Entry in ImportModel.GetSection(Model, Kind) do
			for Name in ReadUsedNames(Entry) do
				local Dependency = EntriesByName[Name]

				if Dependency and Dependency.Kind ~= Kind then
					Dependencies[Dependency.Kind] = true
				end
			end
		end

		DependsOn[Kind] = Dependencies
	end

	local Ordered: {Kind} = {}
	local Placed: {[Kind]: boolean} = {}

	while #Ordered < #Preset do
		local Next: Kind? = nil

		for _, Kind in Preset do
			if Placed[Kind] then
				continue
			end

			local Ready = true

			for Dependency in DependsOn[Kind] do
				if not Placed[Dependency] and DependsOn[Dependency][Kind] == nil then
					Ready = false

					break
				end
			end

			if Ready then
				Next = Kind

				break
			end
		end

		local Chosen = Next or Preset[1]

		Ordered[#Ordered + 1] = Chosen
		Placed[Chosen] = true
	end

	return Ordered
end

-- Moves any entry that is read before its declaration to just before its first reader.
-- Entries that read each other cannot all be ordered; within such a cycle the model order is kept
-- (document entries in document order, then pending entries).
local function HoistDependencies(
	Entries: {Entry},
	EntriesByName: {[string]: Entry},
	Positions: {[Entry]: number}
): {Entry}
	local Output: {Entry} = {}
	local Emitted: {[Entry]: boolean} = {}
	local Visiting: {[Entry]: boolean} = {}
	local Dependencies: {[Entry]: {Entry}} = {}

	local function GetDependencies(Entry: Entry): {Entry}
		local Cached = Dependencies[Entry]

		if Cached then
			return Cached
		end

		local List: {Entry} = {}

		for Name in ReadUsedNames(Entry) do
			local Dependency = EntriesByName[Name]

			if Dependency then
				List[#List + 1] = Dependency
			end
		end

		table.sort(List, function(Left: Entry, Right: Entry): boolean
			return (Positions[Left] or 0) < (Positions[Right] or 0)
		end)

		Dependencies[Entry] = List

		return List
	end

	local function Reaches(From: Entry, Target: Entry): boolean
		local Seen: {[Entry]: boolean} = {}
		local Stack = {From}

		while true do
			local Current = table.remove(Stack)

			if not Current then
				break
			end

			if Current == Target then
				return true
			elseif not Seen[Current] then
				Seen[Current] = true

				for _, Dependency in GetDependencies(Current) do
					Stack[#Stack + 1] = Dependency
				end
			end
		end

		return false
	end

	local function Emit(Entry: Entry)
		if Emitted[Entry] or Visiting[Entry] then
			return
		end

		Visiting[Entry] = true

		for _, Dependency in GetDependencies(Entry) do
			if (Positions[Dependency] or 0) < (Positions[Entry] or 0) or not Reaches(Dependency, Entry) then
				Emit(Dependency)
			end
		end

		Visiting[Entry] = nil
		Emitted[Entry] = true
		Output[#Output + 1] = Entry
	end

	for _, Entry in Entries do
		Emit(Entry)
	end

	return Output
end

local function Render(Settings: SettingsStore.Store, Model: Model): string
	local Output: {string} = {}
	local Preset = Presets[SettingsSnapshot.GetString(Settings, "SectionOrderPreset", "Default")] or Presets.Default
	local SectionPadding = SettingsSnapshot.GetBoolean(Settings, "SectionPadding", true)
	local ModulePadding = SettingsSnapshot.GetBoolean(Settings, "ModulePadding", true)
	local ReferencePadding = SettingsSnapshot.GetBoolean(Settings, "InstancePadding", true)
	local EntriesByName: {[string]: Entry} = {}
	local Positions: {[Entry]: number} = {}
	local Entries: {Entry} = {}
	local ModelOrder: {Entry} = {}

	for _, Kind in Preset do
		for _, Entry in ImportModel.GetSection(Model, Kind) do
			EntriesByName[Entry.Name] = Entry
			ModelOrder[#ModelOrder + 1] = Entry
			Positions[Entry] = #ModelOrder
		end
	end

	-- Document entries in document order, then pending entries in model order.
	table.sort(ModelOrder, function(Left: Entry, Right: Entry): boolean
		local LeftLine = Left.DocumentLine or math.huge
		local RightLine = Right.DocumentLine or math.huge

		return if LeftLine ~= RightLine then LeftLine < RightLine else Positions[Left] < Positions[Right]
	end)

	for Position, Entry in ModelOrder do
		Positions[Entry] = Position
	end

	for _, Kind in OrderKinds(Preset, Model, EntriesByName) do
		local Section = table.clone(ImportModel.GetSection(Model, Kind))

		SortSection(Settings, Kind, Section)
		table.move(Section, 1, #Section, #Entries + 1, Entries)
	end

	local Previous: Entry? = nil

	for _, Entry in HoistDependencies(Entries, EntriesByName, Positions) do
		if not Previous or Previous.Kind ~= Entry.Kind then
			if #Output > 0 and SectionPadding then
				Output[#Output + 1] = ""
			end

			local Comment = CompletionComments.GetLines(Settings, Entry.Kind)

			if Comment then
				table.move(Comment, 1, #Comment, #Output + 1, Output)

				if SectionPadding then
					Output[#Output + 1] = ""
				end
			end
		elseif ShouldPadBetween(Entry.Kind, ModulePadding, ReferencePadding, Previous, Entry) then
			Output[#Output + 1] = ""
		end

		Output[#Output + 1] = Entry.Line
		Previous = Entry
	end

	if #Output > 0 then
		local Comment = CompletionComments.GetMain(Settings)

		if Comment then
			if SectionPadding then
				Output[#Output + 1] = ""
			end

			Output[#Output + 1] = Comment
		end
	end

	return table.concat(Output, "\n")
end

return Render
