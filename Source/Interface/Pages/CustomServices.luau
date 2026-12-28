--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Advanced > Custom services: Create opens a searchable picker of Roblox services (with the script contexts to
        add the picked one for); each added service is a collapsible entry card with its alias, the contexts it is
        offered in, and the autocomplete sources it feeds. Services Roblox does not let plugins index are "Locked" out
        of autocomplete sources; services needing plugin permissions are added for plugins only.

    Design Notes:
        The page edits its own copy of the list and writes the whole list to the settings store after every change.
        Aliases share one namespace with definitions and snippets (Settings/Names). Each card sits in its own Collapse
        so it can slide in when added and out when removed. Which cards are open lives as long as the tab.
]]

local Builder = require("@Interface/Builder")
local Checkbox = require("@Interface/Controls/Checkbox")
local Collapse = require("@Interface/Controls/Collapse")
local DeleteButton = require("@Interface/Controls/DeleteButton")
local Dictionary = require("@Shared/Dictionary")
local EntryCard = require("@Interface/Controls/EntryCard")
local EntryList = require("@Interface/EntryList")
local Names = require("@Settings/Names")
local Page = require("@Interface/Page")
local Picker = require("@Interface/Controls/Picker")
local SettingsEntries = require("@Settings/Entries")
local Style = require("@Interface/Style")
local Text = require("@Interface/Text")
local Tooltip = require("@Interface/Controls/Tooltip")
local ValidatedInput = require("@Interface/Controls/ValidatedInput")
local ValueRow = require("@Interface/Controls/ValueRow")

type Entry = SettingsEntries.CustomServiceEntry

type Card = {
	Wrapper: Collapse.Collapse,
	View: EntryCard.EntryCard,
}

local NoItems = "No services yet. Use Create to add one."
local LockedTip = "Roblox does not let plugins index this service."

local Rules = {
	{
		Selector = ".PickerChecks",
		-- A fixed height like the buttons beside it: the footer sizes to its children, so a share of it would feed back.
		Properties = {Size = UDim2.fromOffset(0, 26), AutomaticSize = Enum.AutomaticSize.X},
		Rules = {
			{
				Selector = "::UIListLayout",
				Properties = {
					FillDirection = Enum.FillDirection.Horizontal,
					VerticalAlignment = Enum.VerticalAlignment.Center,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 16),
				},
			},
		},
	},
} :: {Style.Rule}

local function Detail(Service: string): string
	local Info = Dictionary.Services[Service]

	return if Info then Info.Detail else ""
end

local function Create(): Page.Page
	local Open: {[string]: boolean} = {}

	local function Mount(Host: GuiObject, Context: Page.Context): Page.Controller
		local Settings = Context.Settings
		local Items: {Entry} = {}
		local Cards: {[Entry]: Card} = {}
		local Query = ""

		for _, Item in Settings.CustomServices do
			table.insert(Items, table.clone(Item))
		end

		local function Save()
			Settings:SetCustomServices(Items)
		end

		local List = EntryList({Host = Host, Context = Context, NoItems = NoItems, Icon = "CustomServices", Save = Save})

		-- Header: the alias as it appears in code, plus the real service name when they differ.
		local function SyncHeader(Item: Entry)
			local View = Cards[Item].View

			View.Name.Text = Text.Highlight(Item.Alias, Query)
			View.Detail.Text = if Item.Alias == Item.Service then Text.Escape(Detail(Item.Service)) else Text.Highlight(Item.Service, Query)
		end

		local function Update()
			local Shown = 0

			for Index, Item in Items do
				local Card = Cards[Item]
				local Visible = Text.Matches(`{Item.Service} {Item.Alias}`, Query)

				Card.Wrapper.Instance.LayoutOrder = Index
				Card.Wrapper.Instance.Visible = Visible
				SyncHeader(Item)
				Shown += if Visible then 1 else 0
			end

			List.Summarize(Shown, #Items, #Items, Query)
		end

		-- Entering cards start collapsed to nothing, to slide in.
		local function BuildCard(Item: Entry, IsOpen: boolean, Entering: boolean): Card
			local Locked = SettingsEntries.IsAutocompleteLocked(Item.Service)
			local SelfKey = Names.ServiceKey(Item.Service)

			local function Validate(Value: string): string
				return Names.Problem(Settings, Value, SelfKey, Item.Service)
			end

			local function OnAlias(Value: string)
				if Value ~= Item.Alias then
					Item.Alias = Value
					Item.AliasKey = string.lower(Value)
					List.Save()
					Update()
				end
			end

			-- A checkbox showing Value (unchecked while Disabled); a change is written by Write and saved.
			local function Flag(Label: string, Value: boolean, Disabled: boolean, Write: (Value: boolean) -> ()): Instance
				local function OnChange(Next: boolean)
					Write(Next)
					List.Save()
				end

				return Checkbox.Create(Label, Value and not Disabled, OnChange, Disabled).Instance
			end

			local function OnToggle()
				Open[Item.Service] = not Open[Item.Service]
				Cards[Item].View.SetOpen(Open[Item.Service])
			end

			local function OnRemove()
				local Card = Cards[Item]

				Cards[Item] = nil
				Open[Item.Service] = nil
				List.Delete(Items, Item, Card.Wrapper)
				Update()
			end

			local Alias = ValidatedInput.Create({
				Value = Item.Alias,
				Placeholder = Item.Service,
				Tags = "ValueInput Code",
				Validate = Validate,
				OnCommit = OnAlias,
			})
			local View = EntryCard.Create({
				Open = IsOpen,
				OnToggle = OnToggle,
				Actions = {DeleteButton.Create(OnRemove)},
				Rows = {
					ValueRow.Create({Label = "Alias", Value = Alias}).Instance,
					ValueRow.Create({
						Label = "Available in",
						Value = Builder.Create(Instance.new("Frame"), "Checks", {
							Flag("Client", Item.ShowsOnClient, false, function(Value: boolean)
								Item.ShowsOnClient = Value
							end),
							Flag("Server", Item.ShowsOnServer, false, function(Value: boolean)
								Item.ShowsOnServer = Value
							end),
							Flag("Plugins", Item.ShowsOnPlugin, false, function(Value: boolean)
								Item.ShowsOnPlugin = Value
							end),
						}),
					}).Instance,
					ValueRow.Create({
						Label = "Autocomplete",
						Value = Builder.Create(Instance.new("Frame"), "Checks", {
							Flag("Modules", Item.ModuleAutocomplete, Locked, function(Value: boolean)
								Item.ModuleAutocomplete = Value
							end),
							Flag("Instances", Item.InstanceAutocomplete, Locked, function(Value: boolean)
								Item.InstanceAutocomplete = Value
							end),
						}),
					}).Instance,
				},
			})
			local Card = {Wrapper = Collapse.Create(View.Instance, not Entering), View = View}

			Open[Item.Service] = IsOpen
			View.Tag.Text = "Locked"
			View.Tag.Visible = Locked
			Tooltip.Attach(View.Tag, LockedTip)
			Tooltip.Attach(View.Header, Detail(Item.Service))
			Cards[Item] = Card
			Card.Wrapper.Instance.Parent = List.Stack

			return Card
		end

		local function Add(Service: string, Client: boolean, Server: boolean)
			local Alias = if Names.IsOwned(Settings, Service) then Names.Unique(Settings, Service) else Service
			local Item = SettingsEntries.NewCustomService(Service, Alias, Client, Server)

			table.insert(Items, Item)
			List.Save()

			local Card = BuildCard(Item, true, true)

			Update()
			List.Enter(Card.Wrapper, Card.View.Instance)
		end

		-- Service picker (it orders the services itself); Client and Server are rebuilt per highlighted service, since
		-- services needing plugin permissions are plugin-only.
		local function OpenCreate()
			local Taken: {[string]: boolean} = {}
			local Choices: {Picker.Item<string>} = {}
			local Contexts = {Client = true, Server = true}
			local Options = Builder.Create(Instance.new("Frame"), "PickerChecks")
			local Note = Builder.Create(Instance.new("TextLabel"), "PickerNote")

			for _, Item in Settings.CustomServices do
				Taken[Item.Service] = true
			end

			for Service, Info in Dictionary.Services do
				table.insert(Choices, {
					Name = Service,
					Detail = Info.Detail,
					Tag = if Taken[Service] then "Added" elseif SettingsEntries.IsAutocompleteLocked(Service) then "Locked" else nil,
					Disabled = Taken[Service] == true,
					Value = Service,
				})
			end

			local function SetClient(Value: boolean)
				Contexts.Client = Value
			end

			local function SetServer(Value: boolean)
				Contexts.Server = Value
			end

			local function OnActivate(Item: Picker.Item<string>?)
				local Restricted = Item ~= nil and SettingsEntries.IsPluginOnly(Item.Value)

				Options:ClearAllChildren()
				Builder.Create(Options, "", {
					Checkbox.Create("Client", Contexts.Client and not Restricted, SetClient, Restricted).Instance,
					Checkbox.Create("Server", Contexts.Server and not Restricted, SetServer, Restricted).Instance,
				})
				Note.Text = if not Item
					then ""
					elseif Item.Disabled then `{Item.Name} is already added.`
					elseif Restricted then "Plugin-only: needs plugin permissions."
					else ""
			end

			local function OnPick(Item: Picker.Item<string>)
				Add(Item.Value, Contexts.Client, Contexts.Server)
			end

			Picker.Open({
				Title = "Add service",
				Placeholder = "Search services...",
				ActionLabel = "Add",
				Items = Choices,
				Footer = {Options, Note},
				OnActivate = OnActivate,
				OnPick = OnPick,
			})
		end

		local function Filter(Next: string)
			Query = Next
			Update()
		end

		for _, Item in Items do
			BuildCard(Item, Open[Item.Service] == true, false)
		end

		Update()

		return {Filter = Filter, Create = OpenCreate}
	end

	return {HasCreate = true, Mount = Mount}
end

return {
	Create = Create,
	Rules = Rules,
}
