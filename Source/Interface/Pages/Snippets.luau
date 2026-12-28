--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Advanced > Snippets: each snippet is a collapsible entry card built from the same rows as the settings pages
        (name, description, script contexts), ending in an inline code editor for its source. A snippet without source
        is tagged "No source". Create adds a snippet and focuses its name.

    Design Notes:
        The page edits its own copy of the list and writes the whole list to the settings store after every change;
        source edits are saved once typing pauses (and when the page closes), not on every keystroke. Names share one
        namespace with definitions and service aliases (Settings/Names). The list body is an EntryList. Which cards are
        open lives as long as the tab.
]]

local Builder = require("@Interface/Builder")
local Checkbox = require("@Interface/Controls/Checkbox")
local CodeEditor = require("@Interface/Controls/CodeEditor")
local Collapse = require("@Interface/Controls/Collapse")
local DeleteButton = require("@Interface/Controls/DeleteButton")
local EntryCard = require("@Interface/Controls/EntryCard")
local EntryList = require("@Interface/EntryList")
local Names = require("@Settings/Names")
local Page = require("@Interface/Page")
local SettingsEntries = require("@Settings/Entries")
local Style = require("@Interface/Style")
local Text = require("@Interface/Text")
local ValidatedInput = require("@Interface/Controls/ValidatedInput")
local ValueRow = require("@Interface/Controls/ValueRow")

type Entry = SettingsEntries.SnippetEntry

type Card = {
	Wrapper: Collapse.Collapse,
	View: EntryCard.EntryCard,
	NameInput: TextBox,
}

local NoItems = "No snippets yet. Use Create to add one."

local Rules = {
	{
		Selector = ".SourceRow",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 0, BackgroundColor3 = "$Surface"},
	},
} :: {Style.Rule}

local function Create(): Page.Page
	local Open: {[string]: boolean} = {}

	local function Mount(Host: GuiObject, Context: Page.Context): Page.Controller
		local Settings = Context.Settings
		local Items: {Entry} = {}
		local Cards: {[Entry]: Card} = {}
		local Query = ""

		for _, Item in Settings.Snippets do
			table.insert(Items, table.clone(Item))
		end

		local function Save()
			Settings:SetSnippets(Items)
		end

		local List = EntryList({Host = Host, Context = Context, NoItems = NoItems, Icon = "Snippets", Save = Save})

		local function SyncHeader(Item: Entry)
			local View = Cards[Item].View

			View.Name.Text = Text.Highlight(Item.Name, Query)
			View.Detail.Text = Text.Highlight(Item.Description, Query)
			View.Tag.Visible = not string.find(Item.Source, "%S")
		end

		local function Update()
			local Shown = 0

			for Index, Item in Items do
				local Card = Cards[Item]
				local Visible = Text.Matches(`{Item.Name} {Item.Description}`, Query)

				Card.Wrapper.Instance.LayoutOrder = Index
				Card.Wrapper.Instance.Visible = Visible
				SyncHeader(Item)
				Shown += if Visible then 1 else 0
			end

			List.Summarize(Shown, #Items, #Items, Query)
		end

		-- Entering cards start collapsed to nothing, to slide in.
		local function BuildCard(Item: Entry, IsOpen: boolean, Entering: boolean): Card
			local function Validate(Value: string): string
				return Names.Problem(Settings, Value, Names.SnippetKey(Item.Name))
			end

			local function OnName(Value: string)
				if Value ~= Item.Name then
					Open[Value] = Open[Item.Name]
					Open[Item.Name] = nil
					Item.Name = Value
					Item.SearchKey = string.lower(Value)
					List.Save()
					Update()
				end
			end

			local function OnDescription(Value: string)
				if Value ~= Item.Description then
					Item.Description = Value
					List.Save()
					Update()
				end
			end

			local function OnSource(Source: string)
				Item.Source = Source
				SyncHeader(Item)
				List.SaveLater()
			end

			local function OnToggle()
				Open[Item.Name] = not Open[Item.Name]
				Cards[Item].View.SetOpen(Open[Item.Name])
			end

			local function OnDelete()
				local Card = Cards[Item]

				Cards[Item] = nil
				Open[Item.Name] = nil
				List.Delete(Items, Item, Card.Wrapper)
				Update()
			end

			local NameInput = ValidatedInput.Create({
				Value = Item.Name,
				Placeholder = "SnippetName",
				Tags = "ValueInput Code",
				Validate = Validate,
				OnCommit = OnName,
			})
			local View = EntryCard.Create({
				Open = IsOpen,
				OnToggle = OnToggle,
				Actions = {DeleteButton.Create(OnDelete)},
				Rows = {
					ValueRow.Create({Label = "Name", Value = NameInput}).Instance,
					ValueRow.Create({
						Label = "Description",
						Value = ValidatedInput.Create({
							Value = Item.Description,
							Placeholder = "What this snippet does",
							Tags = "ValueInput",
							OnCommit = OnDescription,
						}),
					}).Instance,
					ValueRow.Create({
						Label = "Available in",
						Value = Builder.Create(Instance.new("Frame"), "Checks", {
							Checkbox.Create("Client", Item.ShowsOnClient, function(Value: boolean)
								Item.ShowsOnClient = Value
								List.Save()
							end).Instance,
							Checkbox.Create("Server", Item.ShowsOnServer, function(Value: boolean)
								Item.ShowsOnServer = Value
								List.Save()
							end).Instance,
							Checkbox.Create("Plugins", Item.ShowsOnPlugin, function(Value: boolean)
								Item.ShowsOnPlugin = Value
								List.Save()
							end).Instance,
						}),
					}).Instance,
					Builder.Create(Instance.new("Frame"), "SourceRow", {
						CodeEditor.Create({Value = Item.Source, Placeholder = "-- Write the snippet's code here", OnChange = OnSource}),
					}),
				},
			})
			local Card = {Wrapper = Collapse.Create(View.Instance, not Entering), View = View, NameInput = NameInput}

			Open[Item.Name] = IsOpen
			View.Tag.Text = "No source"
			Builder.SetTag(View.Tag, "Error", true)
			Cards[Item] = Card
			Card.Wrapper.Instance.Parent = List.Stack

			return Card
		end

		local function CreateItem()
			local Item = {
				Name = Names.Unique(Settings, "Snippet"),
				SearchKey = "",
				Description = "",
				Source = "",
				ShowsOnClient = true,
				ShowsOnServer = true,
				ShowsOnPlugin = true,
			}

			Item.SearchKey = string.lower(Item.Name)
			table.insert(Items, Item)
			List.Save()

			local Card = BuildCard(Item, true, true)

			Update()
			List.Enter(Card.Wrapper, Card.View.Instance, Card.NameInput)
		end

		local function Filter(Next: string)
			Query = Next
			Update()
		end

		for _, Item in Items do
			BuildCard(Item, Open[Item.Name] == true, false)
		end

		Update()

		return {Filter = Filter, Create = CreateItem, Destroy = List.Flush}
	end

	return {HasCreate = true, Mount = Mount}
end

return {
	Create = Create,
	Rules = Rules,
}
