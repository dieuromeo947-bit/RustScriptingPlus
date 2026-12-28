--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Owns the project candidate cache consumed by autocomplete providers.
        Hides roots, watchers, object maps, and refresh scheduling behind a small interface.

    Owned State:
        Owns candidate records, root watchers, and dirty-state transitions until destruction.

    Side Effects:
        Observes project instances and rebuilds only the candidate groups invalidated by those changes.
]]

local ObjectIndex = require("./ObjectIndex")
local Precompute = require("./Precompute")
local ProjectCandidates = require("./Candidates")
local ProjectWatchers = require("./Watchers")
local ProjectRoots = require("./Roots")
local ProjectWorld = require("./World")

local SettingsInvalidation = require("@Settings/Invalidation")
local SettingsStore = require("@Settings/Store")
local SettingsSnapshot = require("@Settings/Snapshot")

export type Index = {
	GetActiveScript: (Index) -> LuaSourceContainer?,
	IsGroupDirty: (Index, ProjectWatchers.DirtyGroup) -> boolean,
	ForEachModules: (Index, (ProjectCandidates.Candidate) -> boolean) -> (),
	ForEachMatchingModules: (Index, string, boolean?, (ProjectCandidates.Candidate) -> boolean) -> (),
	ForEachReferences: (Index, (ProjectCandidates.Candidate) -> boolean) -> (),
	ForEachMatchingReferences: (Index, string, boolean?, (ProjectCandidates.Candidate) -> boolean) -> (),
	ForEachDefinitions: (Index, (ProjectCandidates.Candidate) -> boolean) -> (),
	ApplyInvalidation: (Index, SettingsInvalidation.Result) -> (),
	SetActiveScript: (Index, LuaSourceContainer?) -> (),
	RefreshDirty: (Index) -> (),
	Destroy: (Index) -> (),
}

type IndexData = Index & {
	Settings: SettingsStore.Store,
	World: ProjectWorld.Adapter,
	ActiveScript: LuaSourceContainer?,
	Roots: ProjectRoots.Roots,
	Watchers: ProjectWatchers.Controller,
	Modules: ObjectIndex.ObjectIndex,
	References: ObjectIndex.ObjectIndex,
	Definitions: {ProjectCandidates.Candidate},
	RootConnections: {RBXScriptConnection},
	RootsDirty: boolean,
	RefreshScheduled: boolean,
	Destroyed: boolean,
}

local function ReadNoImportTag(Settings: SettingsStore.Store): string
	return SettingsSnapshot.GetOptionalString(Settings, "NoImportTag") or ""
end

local function ReadCustomNameAttribute(Settings: SettingsStore.Store): string
	return SettingsSnapshot.GetOptionalString(Settings, "CustomNameAttribute") or ""
end

local function MarkRootsDirty(Data: IndexData)
	Data.RootsDirty = true
	Data.Watchers:MarkDirty("Modules")
	Data.Watchers:MarkDirty("References")
end

local function RefreshRoots(Data: IndexData)
	local Roots = ProjectRoots.Resolve(Data.Settings, Data.ActiveScript, Data.World)

	if ProjectRoots.Equal(Data.Roots.Modules, Roots.Modules) and ProjectRoots.Equal(Data.Roots.References, Roots.References) then
		return
	end

	Data.Roots = Roots
	Data.Watchers:BindRoots(Roots.Modules, Roots.References)
	Data.Watchers:MarkDirty("Modules")
	Data.Watchers:MarkDirty("References")
end

local function RefreshObjects(
	Data: IndexData,
	Group: "Modules" | "References",
	Objects: ObjectIndex.ObjectIndex,
	Roots: {Instance},
	Options: Precompute.Options
)
	if Data.Watchers:IsFullDirty(Group) then
		Objects:Rebuild(Roots, Options)
	else
		Objects:Update(Data.Watchers:ConsumeChanges(Group), Roots, Options)
	end

	Data.Watchers:ClearDirty(Group)
end

local function RefreshDirty(self: Index)
	local Data = self :: IndexData

	if Data.Destroyed then
		return
	end

	if Data.RootsDirty then
		Data.RootsDirty = false
		RefreshRoots(Data)
	end

	if not Data.Watchers:HasDirty() then
		return
	end

	local Options = Precompute.ReadOptions(Data.Settings, Data.ActiveScript)

	if Data.Watchers:IsDirty("Modules") then
		RefreshObjects(Data, "Modules", Data.Modules, Data.Roots.Modules, Options)
	end

	if Data.Watchers:IsDirty("References") then
		RefreshObjects(Data, "References", Data.References, Data.Roots.References, Options)
	end

	if Data.Watchers:IsDirty("Definitions") then
		Data.Definitions = Precompute.BuildDefinitions(Options)
		Data.Watchers:ClearDirty("Definitions")
	end
end

local function ScheduleRefresh(Data: IndexData)
	if Data.Destroyed or Data.RefreshScheduled then
		return
	end

	Data.RefreshScheduled = true
	task.defer(function()
		Data.RefreshScheduled = false
		RefreshDirty(Data)
	end)
end

local function IsGroupDirty(self: Index, Group: ProjectWatchers.DirtyGroup): boolean
	local Data = self :: IndexData

	return Data.Watchers:IsDirty(Group)
end

local function GetActiveScript(self: Index): LuaSourceContainer?
	local Data = self :: IndexData

	return Data.ActiveScript
end

local function ForEachModules(self: Index, Visit: (ProjectCandidates.Candidate) -> boolean)
	local Data = self :: IndexData

	Data.Modules:ForEach(Visit)
end

local function ForEachMatchingModules(
	self: Index,
	SearchKey: string,
	AllowShortSearch: boolean?,
	Visit: (ProjectCandidates.Candidate) -> boolean
)
	local Data = self :: IndexData

	Data.Modules:ForEachMatching(SearchKey, AllowShortSearch, Visit)
end

local function ForEachReferences(self: Index, Visit: (ProjectCandidates.Candidate) -> boolean)
	local Data = self :: IndexData

	Data.References:ForEach(Visit)
end

local function ForEachMatchingReferences(
	self: Index,
	SearchKey: string,
	AllowShortSearch: boolean?,
	Visit: (ProjectCandidates.Candidate) -> boolean
)
	local Data = self :: IndexData

	Data.References:ForEachMatching(SearchKey, AllowShortSearch, Visit)
end

local function ForEachDefinitions(self: Index, Visit: (ProjectCandidates.Candidate) -> boolean)
	local Data = self :: IndexData

	for _, Candidate in Data.Definitions do
		if Visit(Candidate) then
			return
		end
	end
end

local function ApplyInvalidation(self: Index, Invalidation: SettingsInvalidation.Result)
	local Data = self :: IndexData

	if Data.Destroyed then
		return
	end

	local Tags = Invalidation.Tags

	if Tags.ModuleCandidates or Tags.ReferenceCandidates then
		Data.RootsDirty = true
		Data.Watchers:BindTag(ReadNoImportTag(Data.Settings))
		Data.Watchers:BindAttribute(ReadCustomNameAttribute(Data.Settings))
	end

	if Tags.ModuleCandidates then
		Data.Watchers:MarkDirty("Modules")
	end

	if Tags.ReferenceCandidates then
		Data.Watchers:MarkDirty("References")
	end

	if Tags.DefinitionCandidates then
		Data.Watchers:MarkDirty("Definitions")
	end
end

local function SetActiveScript(self: Index, Script: LuaSourceContainer?)
	local Data = self :: IndexData

	if Data.Destroyed then
		return
	end

	Data.ActiveScript = Script
	MarkRootsDirty(Data)
	Data.Watchers:MarkDirty("Definitions")
	RefreshDirty(self)
end

local function Destroy(self: Index)
	local Data = self :: IndexData

	if Data.Destroyed then
		return
	end

	Data.Destroyed = true
	Data.Watchers:Destroy()

	for _, Connection in Data.RootConnections do
		Connection:Disconnect()
	end

	Data.Modules:Clear()
	Data.References:Clear()
	Data.ActiveScript = nil
	table.clear(Data.Roots.Modules)
	table.clear(Data.Roots.References)
	table.clear(Data.Definitions)
	table.clear(Data.RootConnections)
end

local function Build(Settings: SettingsStore.Store, World: ProjectWorld.Adapter?, TagSource: ProjectWatchers.TagSource?): Index
	local ResolvedWorld = World or ProjectWorld()
	local Roots = ProjectRoots.Resolve(Settings, nil, ResolvedWorld)
	local Data: IndexData

	local Watchers = ProjectWatchers(TagSource, function()
		ScheduleRefresh(Data)
	end)

	Data = {
		Settings = Settings,
		World = ResolvedWorld,
		ActiveScript = nil,
		Roots = Roots,
		Watchers = Watchers,
		Modules = ObjectIndex("Modules"),
		References = ObjectIndex("References"),
		Definitions = {},
		RootConnections = {},
		RootsDirty = false,
		RefreshScheduled = false,
		Destroyed = false,
		GetActiveScript = GetActiveScript,
		IsGroupDirty = IsGroupDirty,
		ForEachModules = ForEachModules,
		ForEachMatchingModules = ForEachMatchingModules,
		ForEachReferences = ForEachReferences,
		ForEachMatchingReferences = ForEachMatchingReferences,
		ForEachDefinitions = ForEachDefinitions,
		ApplyInvalidation = ApplyInvalidation,
		SetActiveScript = SetActiveScript,
		RefreshDirty = RefreshDirty,
		Destroy = Destroy,
	} :: IndexData

	Watchers:BindTag(ReadNoImportTag(Settings))
	Watchers:BindAttribute(ReadCustomNameAttribute(Settings))
	Watchers:BindRoots(Roots.Modules, Roots.References)
	Watchers:MarkDirty("Modules")
	Watchers:MarkDirty("References")
	Watchers:MarkDirty("Definitions")

	if not World then
		local function OnRootChanged()
			MarkRootsDirty(Data)
		end

		Data.RootConnections[#Data.RootConnections + 1] = game.ChildAdded:Connect(OnRootChanged)
		Data.RootConnections[#Data.RootConnections + 1] = game.ChildRemoved:Connect(OnRootChanged)
	end

	return Data
end

return Build
