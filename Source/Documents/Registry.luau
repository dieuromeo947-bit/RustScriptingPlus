--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Owns the mapping between ScriptDocuments and incremental document caches.

    Owned State:
        Owns document text, structure state, and hierarchy-path connections for tracked scripts.

    Side Effects:
        Subscribes to document and script hierarchy/name changes and disconnects them on close or destruction.

    Design Notes:
        Oversized documents remain registered as bounded text caches but are excluded from expensive scanning.
        Studio reports the changes of one edit last position first, each range in the text before the edit, so
        applying them in order keeps every range valid. ApplyChanges rebuilds from the supplied full text when
        changes arrive in any other order. Each change is narrowed to the lines it alters before it is applied.
]]

local DocumentStructure = require("./Structure")
local Buffer = require("./Buffer")
local Limits = require("./Limits")
local NarrowChange = require("./NarrowChange")
local SettingsDefinitions = require("@Settings/Definitions")
local SettingsStore = require("@Settings/Store")
local StringPath = require("@Shared/StringPath")

export type Cache = {
	Document: ScriptDocument,
	Script: LuaSourceContainer?,
	IsCommandBar: boolean,
	Text: Buffer.Text,
	ScriptPath: {string},
	Structure: DocumentStructure.Index?,
}

type CacheData = Cache & {
	Version: number,
	PathConnections: {RBXScriptConnection},
}

export type Change = Buffer.Change

export type Changes = Buffer.Changes

export type Registry = {
	Open: (Registry, ScriptDocument, LuaSourceContainer?, boolean, string) -> Cache,
	ApplyChanges: (Registry, ScriptDocument, Changes, string, ((Cache) -> ())?) -> Cache?,
	Close: (Registry, ScriptDocument) -> (),
	Get: (Registry, ScriptDocument) -> Cache?,
	GetByScript: (Registry, LuaSourceContainer) -> Cache?,
	ApplySettings: (Registry, SettingsStore.Store) -> (),
	Destroy: (Registry) -> (),
}

type RegistryData = Registry & {
	Documents: {[ScriptDocument]: CacheData},
	Scripts: {[LuaSourceContainer]: CacheData},
	Policy: Limits.Policy,
	-- The definitions document structures recognize; a changed catalog rebuilds them.
	DefinitionCatalog: SettingsDefinitions.Catalog,
}

local function DisconnectPath(Cache: CacheData)
	for _, Connection in Cache.PathConnections do
		Connection:Disconnect()
	end

	table.clear(Cache.PathConnections)
end

-- Rebuilds ScriptPath and keeps it current while the script is renamed or reparented.
local function BindPath(Cache: CacheData)
	DisconnectPath(Cache)
	Cache.ScriptPath = StringPath.BuildInstancePath(Cache.Script)

	local function Refresh()
		Cache.ScriptPath = StringPath.BuildInstancePath(Cache.Script)
	end

	local function Rebind()
		BindPath(Cache)
	end

	local Current = Cache.Script

	if Current then
		table.insert(Cache.PathConnections, Current.AncestryChanged:Connect(Rebind))
	end

	while Current do
		table.insert(Cache.PathConnections, Current:GetPropertyChangedSignal("Name"):Connect(Refresh))
		Current = Current.Parent
	end
end

local function RemoveCache(Data: RegistryData, Cache: CacheData)
	DisconnectPath(Cache)

	local Script = Cache.Script

	if Script then
		Data.Scripts[Script] = nil
	end
end

local function StoreCache(Data: RegistryData, Cache: CacheData)
	Data.Documents[Cache.Document] = Cache

	local Script = Cache.Script

	if Script then
		Data.Scripts[Script] = Cache
	end
end

local function BuildCache(
	Document: ScriptDocument,
	Script: LuaSourceContainer?,
	IsCommandBar: boolean,
	Text: string,
	Version: number,
	Policy: Limits.Policy,
	DefinitionCatalog: SettingsDefinitions.Catalog
): CacheData
	local Data = Buffer(Text, Policy)
	local Cache = {
		Document = Document,
		Script = Script,
		IsCommandBar = IsCommandBar,
		Version = Version,
		Text = Data,
		ScriptPath = {},
		PathConnections = {},
		Structure = if Data.Size.Oversized then nil else DocumentStructure.Build(Data, DefinitionCatalog),
	}

	BindPath(Cache)

	return Cache
end

local function Open(
	self: RegistryData,
	Document: ScriptDocument,
	Script: LuaSourceContainer?,
	IsCommandBar: boolean,
	Text: string
): Cache
	local Existing = self.Documents[Document]

	if Existing then
		RemoveCache(self, Existing)
	end

	local Cache = BuildCache(Document, Script, IsCommandBar, Text, 1, self.Policy, self.DefinitionCatalog)

	if Script then
		local Previous = self.Scripts[Script]

		if Previous and Previous.Document ~= Document then
			RemoveCache(self, Previous)
			self.Documents[Previous.Document] = nil
		end
	end

	StoreCache(self, Cache)

	return Cache
end

-- Whether each change ends at or before the start of the one listed before it.
local function IsLastFirst(Changes: Changes): boolean
	for Index = 2, #Changes do
		local Previous = Changes[Index - 1].range.start
		local End = Changes[Index].range["end"]

		if End.line > Previous.line or End.line == Previous.line and End.character > Previous.character then
			return false
		end
	end

	return true
end

local function ApplyChanges(
	self: RegistryData,
	Document: ScriptDocument,
	Changes: Changes,
	Text: string,
	OnUpdated: ((Cache) -> ())?
): Cache?
	local Existing = self.Documents[Document]

	if not Existing then
		return nil
	end

	local Cache = Existing

	if IsLastFirst(Changes) then
		for _, ReportedChange in Changes do
			for _, Change in NarrowChange(Cache.Text.Lines, ReportedChange) do
				local Lines = Cache.Text.Lines
				local OldLineText = Lines[Change.range.start.line] or ""
				local OldLineCount = #Lines

				Cache.Text:ApplyChange(Change)

				local Structure = Cache.Structure

				if Structure then
					if not pcall(Structure.ApplyChange, Structure, Cache.Text, Change, OldLineCount, OldLineText) then
						Cache.Structure = nil
					end
				end
			end
		end

		Cache.Version += 1
		Cache.Text.Size = Limits.Measure(Cache.Text.Lines, Cache.Text.CharacterCount, self.Policy)

		if Cache.Text.Size.Oversized then
			Cache.Structure = nil
		elseif not Cache.Structure then
			Cache.Structure = DocumentStructure.Build(Cache.Text, self.DefinitionCatalog)
		end
	else
		RemoveCache(self, Existing)
		Cache = BuildCache(Document, Existing.Script, Existing.IsCommandBar, Text, Existing.Version + 1, self.Policy, self.DefinitionCatalog)
		StoreCache(self, Cache)
	end

	if OnUpdated then
		OnUpdated(Cache)
	end

	return Cache
end

local function Close(self: RegistryData, Document: ScriptDocument)
	local Cache = self.Documents[Document]

	if Cache then
		RemoveCache(self, Cache)
		self.Documents[Document] = nil
	end
end

local function Get(self: RegistryData, Document: ScriptDocument): Cache?
	return self.Documents[Document]
end

local function GetByScript(self: RegistryData, Script: LuaSourceContainer): Cache?
	return self.Scripts[Script]
end

local function ApplySettings(self: RegistryData, Settings: SettingsStore.Store)
	local Policy = Limits.ReadPolicy(Settings)
	local CatalogChanged = Settings.Definitions ~= self.DefinitionCatalog

	if Policy.MaxCharacters == self.Policy.MaxCharacters and Policy.MaxLines == self.Policy.MaxLines and not CatalogChanged then
		return
	end

	self.Policy = Policy
	self.DefinitionCatalog = Settings.Definitions

	for _, Cache in self.Documents do
		Cache.Text.Size = Limits.Measure(Cache.Text.Lines, Cache.Text.CharacterCount, Policy)

		if Cache.Text.Size.Oversized then
			Cache.Structure = nil
		elseif CatalogChanged or not Cache.Structure then
			Cache.Structure = DocumentStructure.Build(Cache.Text, self.DefinitionCatalog)
		end
	end
end

local function Destroy(self: RegistryData)
	for _, Cache in self.Documents do
		DisconnectPath(Cache)
	end

	table.clear(self.Documents)
	table.clear(self.Scripts)
end

local function Build(Settings: SettingsStore.Store): Registry
	return {
		Documents = {},
		Scripts = {},
		Policy = Limits.ReadPolicy(Settings),
		DefinitionCatalog = Settings.Definitions,
		Open = Open,
		ApplyChanges = ApplyChanges,
		Close = Close,
		Get = Get,
		GetByScript = GetByScript,
		ApplySettings = ApplySettings,
		Destroy = Destroy,
	} :: Registry
end

return Build
