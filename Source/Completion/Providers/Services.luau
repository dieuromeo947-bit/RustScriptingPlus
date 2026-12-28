--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Offers Roblox services and user-defined services as completions that import the service.
        Does not scan the project; service names come from the dictionary and settings.

    Owned State:
        Service records and their import aliases are precomputed once per case mode, then sorted per sort order.
]]

local EditPlan = require("@Completion/EditPlan")
local ImportPlan = require("@Completion/ImportPlan")
local ImportSource = require("@Completion/ImportSource")
local CompletionItems = require("@Completion/Items")
local CompletionSession = require("@Completion/Session")

local DocumentRegistry = require("@Documents/Registry")
local Entries = require("@Settings/Entries")
local SettingsSnapshot = require("@Settings/Snapshot")
local Dictionary = require("@Shared/Dictionary")
local NamePolicy = require("@Shared/NamePolicy")
local MatchesQuery = require("@Shared/Search")
local ScriptContext = require("@Shared/ScriptContext")

type ServiceRecord = {
	ServiceName: string,
	SearchKey: string,
	Tags: {Enum.CompletionItemTag}?,
	LocalNames: {[string]: string},
	LocalKeys: {[string]: string},
}

local DefaultDetail = "Roblox service."

local CaseModes = {"Automatic", "Pascal", "Camel", "Snake"}

local Records: {ServiceRecord} = {}

for Name, Info in Dictionary.Services do
	local LocalNames: {[string]: string} = {}
	local LocalKeys: {[string]: string} = {}

	for _, Mode in CaseModes do
		-- The Workspace service may take the `workspace` global's name: both stand for the same instance.
		local LocalName = if Name == "Workspace" and (Mode == "Camel" or Mode == "Snake")
			then "workspace"
			else NamePolicy.ToImportAlias(Name, Mode) or Name

		LocalNames[Mode] = LocalName
		LocalKeys[Mode] = string.lower(LocalName)
	end

	Records[#Records + 1] = {
		ServiceName = Name,
		SearchKey = string.lower(Name),
		Tags = Info.Tags,
		LocalNames = LocalNames,
		LocalKeys = LocalKeys,
	}
end

table.sort(Records, function(Left: ServiceRecord, Right: ServiceRecord): boolean
	return Left.ServiceName < Right.ServiceName
end)

-- Direction orders names by length, shortest first when positive.
local function SortByLength(Direction: number): {ServiceRecord}
	local Sorted = table.clone(Records)

	table.sort(Sorted, function(Left: ServiceRecord, Right: ServiceRecord): boolean
		local LengthDifference = #Left.ServiceName - #Right.ServiceName

		if LengthDifference ~= 0 then
			return LengthDifference * Direction < 0
		end

		return Left.ServiceName < Right.ServiceName
	end)

	return Sorted
end

local SortedRecords = {
	Alphabetical = Records,
	Ascending = SortByLength(1),
	Descending = SortByLength(-1),
}

local function IsPluginDebugContext(Script: LuaSourceContainer?): boolean
	if ScriptContext.Read(Script) == "Plugin" then
		return true
	end

	local Service = game:FindService("PluginDebugService")

	return Script ~= nil and Service ~= nil and Script:IsDescendantOf(Service)
end

local function CanUse(Entry: Entries.CustomServiceEntry, Cache: DocumentRegistry.Cache): boolean
	if Entry.ServiceKey == "plugindebugservice" then
		return Entry.ShowsOnPlugin and IsPluginDebugContext(Cache.Script)
	end

	return ScriptContext.IsVisible(Entry, Cache.Script, Cache.IsCommandBar)
end

local function AppendService(
	Session: CompletionSession.Session,
	ServiceName: string,
	LocalName: string,
	Tags: {Enum.CompletionItemTag}?
)
	local Cache = Session.Cache
	local Context = Session.Context

	if not Session:CanAdd(ServiceName, LocalName) then
		return
	end

	if Cache.Structure
		and (
			Cache.Structure:HasVisibleBinding(LocalName, Context.Position.Line)
			or Cache.Structure:GetVisibleImportBySource("Service", ServiceName, Context.Position.Line) ~= nil
		)
	then
		return
	end

	local IsInline = Context.ServiceInline or Context.ServiceInlineDeclaration
	local Edit = if IsInline
		then ImportPlan.BuildServiceEdit({
			Settings = Session.Settings,
			Cache = Cache,
			Context = Context,
			ServiceName = ServiceName,
			LocalName = LocalName,
		})
		else EditPlan.BuildReplaceEdit(Context, LocalName)
	local Info = Dictionary.Services[ServiceName]

	Session:Append(
		CompletionItems.FromService(
			ServiceName,
			LocalName,
			if Info then Info.Detail else DefaultDetail,
			Tags,
			Edit,
			if Context.ServiceInlineDeclaration
				then Edit.newText
				else ImportSource.BuildServiceExpression(Context.SourceOptions, ServiceName),
			IsInline
		)
	)
end

local function Provide(Session: CompletionSession.Session)
	local Settings = Session.Settings
	local Context = Session.Context
	local CustomNames: {[string]: boolean} = {}
	local OrderedRecords = SortedRecords[Context.Options.ServiceSort]
	local ServiceCase = NamePolicy.NormalizeCaseMode(SettingsSnapshot.GetString(Settings, "ServiceCase", "Automatic"))

	for _, Entry in Settings.CustomServices do
		if Session:IsFull() then
			break
		end

		CustomNames[Entry.ServiceKey] = true

		if CanUse(Entry, Session.Cache)
			and (
				MatchesQuery(Entry.AliasKey, Context.SearchKey, Context.IsExplicit)
				or MatchesQuery(Entry.ServiceKey, Context.SearchKey, Context.IsExplicit)
			)
		then
			AppendService(Session, Entry.Service, Entry.Alias, nil)
		end
	end

	for _, Record in OrderedRecords do
		if Session:IsFull() then
			break
		end

		if CustomNames[Record.SearchKey]
			or not (
				MatchesQuery(Record.SearchKey, Context.SearchKey, Context.IsExplicit)
				or MatchesQuery(Record.LocalKeys[ServiceCase], Context.SearchKey, Context.IsExplicit)
			)
			or (Record.ServiceName == "PluginDebugService" and not IsPluginDebugContext(Session.Cache.Script))
		then
			continue
		end

		AppendService(Session, Record.ServiceName, Record.LocalNames[ServiceCase], Record.Tags)
	end
end

return Provide
