--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        An auto-complete settings page: one collapsible card per section, one row per setting (label | divider |
        value). Booleans are switches, choices open a dropdown, text and numbers are typed in the cell (empty while
        equal to the default, which shows as the placeholder; focusing fills in the default to edit).
        Clicking a row selects it; hovering it shows its info button, which opens the description strip.
        Searching filters rows by label and key, opens the cards with matches and hides the rest.
        A page with a note shows it above the cards, hidden while searching.

    Design Notes:
        A card's saved open state belongs to the tab, so it survives page switches. While searching, clicking a card
        header only overrides that search's view; the saved state never changes behind the user's back.
        Rows follow the settings store, so values changed elsewhere (reset, another page) show at once.
]]

local Builder = require("@Interface/Builder")
local Collapse = require("@Interface/Controls/Collapse")
local Empty = require("@Interface/Controls/Empty")
local InfoPanel = require("@self/InfoPanel")
local Layout = require("@self/Layout")
local Menu = require("@Interface/Controls/Menu")
local Page = require("@Interface/Page")
local Schema = require("@Settings/Schema")
local Scroll = require("@Interface/Controls/Scroll")
local Section = require("@Interface/Controls/Section")
local Style = require("@Interface/Style")
local Text = require("@Interface/Text")
local Toggle = require("@Interface/Controls/Toggle")
local ValidatedInput = require("@Interface/Controls/ValidatedInput")
local ValueRow = require("@Interface/Controls/ValueRow")

type Row = {
	Entry: Schema.Entry,
	Instance: Frame,
	Text: TextLabel,
	Shell: Collapse.Collapse,
	Sync: () -> (),
	Focus: (() -> ())?,
	Match: boolean,
}

type Card = {
	Section: Layout.Section,
	View: Section.Section,
	Badge: TextLabel,
	Rows: {Row},
	Matches: number,
	SearchOpen: boolean?,
}

type Cell = {
	Control: GuiObject,
	Sync: () -> (),
	Focus: (() -> ())?,
}

local NumberProblem = "Use a whole number."

local Rules = {
	{
		Selector = ".SettingsPage",
		Rules = {
			{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder}},
		},
	},
	{
		Selector = ".SettingsPage >.Scroll",
		Priority = 2,
		Properties = {Size = UDim2.fromScale(1, 0)},
		Rules = {{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}}},
	},
	{
		Selector = ".PageNote",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 0, BackgroundColor3 = "$Inset"},
		Rules = {
			{Selector = "::UICorner", Properties = {CornerRadius = "$Radius"}},
			{Selector = "::UIStroke", Properties = {Color = "$Border", ApplyStrokeMode = Enum.ApplyStrokeMode.Border}},
			{Selector = "::UIPadding", Properties = {PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 10), PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12)}},
			{Selector = "::UIListLayout", Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8)}},
			{Selector = ">.Icon", Properties = {Size = UDim2.fromOffset(16, 16)}},
			{
				Selector = ">.PageNoteText",
				Properties = {
					Size = UDim2.fromScale(0, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					RichText = true,
					TextWrapped = true,
					LineHeight = 1.25,
					TextColor3 = "$Soft",
					TextXAlignment = Enum.TextXAlignment.Left,
				},
				Rules = {{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}}},
			},
		},
	},
	{
		Selector = ".InfoButton",
		Properties = {Size = UDim2.fromOffset(16, 16), Text = "", Interactable = false},
		Rules = {
			{
				Selector = ">.Icon",
				Properties = {AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(14, 14), ImageTransparency = 1},
				Transitions = {ImageTransparency = "$Fast"},
			},
		},
	},
	{
		Selector = ".Row.Hovered",
		Priority = 2,
		Rules = {
			{
				Selector = ">.Label",
				Rules = {{Selector = ">.InfoButton", Properties = {Interactable = true}, Rules = {{Selector = ">.Icon", Properties = {ImageTransparency = 0.15}}}}},
			},
		},
	},
	{
		Selector = ".ToggleCell",
		Properties = {Size = UDim2.fromScale(1, 1)},
		Rules = {
			{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(0, 14)}},
			{Selector = "::UIListLayout", Properties = {VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder}},
		},
	},
	{
		Selector = ".ValueSelect",
		Properties = {Size = UDim2.fromScale(1, 1), Text = "", BackgroundTransparency = 1, BackgroundColor3 = "$Surface"},
		Transitions = {BackgroundTransparency = "$Fast"},
		Rules = {
			{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 10)}},
			{
				Selector = "::UIListLayout",
				Properties = {
					FillDirection = Enum.FillDirection.Horizontal,
					VerticalAlignment = Enum.VerticalAlignment.Center,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 6),
				},
			},
			-- Inside the cell, so it stays within the row's lines.
			{
				Selector = "::UIStroke",
				Properties = {Color = "$Accent", Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, BorderStrokePosition = Enum.BorderStrokePosition.Inner},
				Transitions = {Transparency = "$Fast"},
			},
			{
				Selector = ">.SelectLabel",
				Properties = {Size = UDim2.fromScale(0, 1), TextColor3 = "$Strong", TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd},
				Rules = {{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}}},
			},
			{Selector = ">.SelectArrow", Properties = {Size = UDim2.fromOffset(12, 12)}, Rules = {{Selector = ">.Icon", Properties = {ImageTransparency = 0.3}}}},
		},
	},
	{
		Selector = ".ValueSelect.MenuAnchor",
		Priority = 2,
		Properties = {BackgroundTransparency = 0},
		Rules = {
			{Selector = "::UIStroke", Properties = {Transparency = 0}},
			{Selector = ">.SelectArrow", Rules = {{Selector = ">.Icon", Properties = {Rotation = 180}}}},
		},
	},
} :: {Style.Rule}

table.move(InfoPanel.Rules, 1, #InfoPanel.Rules, #Rules + 1, Rules)

local function ValidateNumber(Source: string): string
	return if Source == "" or string.match(Source, "^%d+$") then "" else NumberProblem
end

-- The note above a page's cards, showing Text (rich text).
local function BuildNote(Text: string): Frame
	local Label = Builder.Create(Instance.new("TextLabel"), "PageNoteText")

	Label.Text = Text

	return Builder.Create(Instance.new("Frame"), "PageNote", {Builder.Icon("Info"), Label})
end

-- A page showing Data's sections; the cards' open states live as long as the tab.
local function Create(Data: Layout.Page): Page.Page
	local Open: {[Layout.Section]: boolean} = {}

	for _, Group in Data.Sections do
		Open[Group] = true
	end

	local function Mount(Host: GuiObject, Context: Page.Context): Page.Controller
		local Settings = Context.Settings
		local Info = InfoPanel.Create(Settings)
		local Nothing = Empty.Create(Empty.NoMatch)
		local Note = if Data.Note then BuildNote(Data.Note) else nil
		local Stack = Builder.Create(Instance.new("Frame"), "Stack")
		local Scrolling = Scroll.Create({Stack})
		local Area = Scrolling.Area
		local Rows: {Row} = {}
		local RowsByKey: {[string]: Row} = {}
		local Cards: {Card} = {}
		local Selected: Row? = nil
		local Query = ""
		local Claimed = false

		-- Attached first, so the cards are built in place instead of moved there afterwards.
		Builder.Create(Host, "SettingsPage", {Scrolling.Instance, Info.Instance})

		local function MarkChanged(Row: Row)
			Builder.SetTag(Row.Instance, "Changed", Settings:Get(Row.Entry.Key) ~= Row.Entry.Default)
		end

		-- Selection change hides the description unless it belongs to the newly selected row.
		local function Select(Row: Row?)
			if Selected == Row then
				return
			end

			local Previous = Selected

			if Previous then
				Builder.SetTag(Previous.Instance, "Selected", false)
			end

			Selected = Row

			if Row then
				Builder.SetTag(Row.Instance, "Selected", true)
			end

			if Info.Current() ~= (if Row then Row.Entry else nil) then
				Info.Hide()
			end
		end

		local function BuildToggle(Entry: Schema.Entry, OnSelect: () -> ()): Cell
			local Switch = Toggle.Create(Settings:Get(Entry.Key) == true, function(Next: boolean)
				OnSelect()
				Settings:Set(Entry.Key, Next)
			end)

			local function Sync()
				Switch.Set(Settings:Get(Entry.Key) == true)
			end

			return {Control = Builder.Create(Instance.new("Frame"), "ToggleCell", {Switch.Instance}), Sync = Sync}
		end

		local function BuildSelect(Entry: Schema.Entry, OnSelect: () -> ()): Cell
			local Label = Builder.Create(Instance.new("TextLabel"), "SelectLabel")
			local Button = Builder.Create(Instance.new("TextButton"), "ValueSelect", {Label, Builder.TurningIcon("Dropdown", "SelectArrow")})

			local function Sync()
				Label.Text = InfoPanel.OptionLabel(Entry, Settings:Get(Entry.Key))
			end

			Button.Activated:Connect(function()
				OnSelect()
				Menu.Open(Button, Entry.Options or {}, tostring(Settings:Get(Entry.Key)), function(Key: string)
					Settings:Set(Entry.Key, Key)
				end)
			end)

			return {Control = Button, Sync = Sync}
		end

		-- Text and numbers: empty while equal to the default (the placeholder shows it); focus fills it in to edit.
		local function BuildInput(Entry: Schema.Entry, OnSelect: () -> ()): Cell
			local DefaultText = if Entry.Default == nil then "" else tostring(Entry.Default)
			local IsNumber = Entry.Kind == "Number"

			local function Shown(): string
				local Current = Settings:Get(Entry.Key)

				return if Current == Entry.Default or Current == nil then "" else tostring(Current)
			end

			local function Commit(Source: string)
				Settings:Set(Entry.Key, if Source == "" then Entry.Default elseif IsNumber then tonumber(Source) else Source)
			end

			local Input = ValidatedInput.Create({
				Value = Shown(),
				Placeholder = if DefaultText == "" then "none" else DefaultText,
				Tags = "ValueInput",
				Validate = if IsNumber then ValidateNumber else nil,
				OnCommit = Commit,
			})

			local function Sync()
				if not Input:IsFocused() and not Input:HasTag("Invalid") then
					Input.Text = Shown()
				end
			end

			local function Focus()
				Input:CaptureFocus()
			end

			Input.Focused:Connect(function()
				OnSelect()

				if Input.Text == "" and DefaultText ~= "" then
					Input.Text = DefaultText
					Input.SelectionStart = 1
					Input.CursorPosition = #DefaultText + 1
				end
			end)
			-- After the commit: a value equal to the default empties the cell again, even when the store did not change.
			Input.FocusLost:Connect(function()
				task.defer(Sync)
			end)

			return {Control = Input, Sync = Sync, Focus = Focus}
		end

		local function BuildRow(Key: string): Row
			local Entry = assert(Schema.Get(Key), `Unknown setting {Key}`)
			local Built: Row? = nil

			local function OnSelect()
				Claimed = true
				Select(Built)
			end

			local Value: Cell = if Entry.Kind == "Boolean"
				then BuildToggle(Entry, OnSelect)
				elseif Entry.Kind == "Select" then BuildSelect(Entry, OnSelect)
				else BuildInput(Entry, OnSelect)
			local InfoButton = Builder.Create(Instance.new("TextButton"), "InfoButton", {Builder.Icon("Info")})
			local View = ValueRow.Create({Label = Entry.Label, Value = Value.Control, Changeable = true, Extras = {InfoButton}})
			local Row = {
				Entry = Entry,
				Instance = View.Instance,
				Text = View.Text,
				Shell = Collapse.Create(View.Instance, true),
				Sync = Value.Sync,
				Focus = Value.Focus,
				Match = true,
			} :: Row

			Built = Row
			Value.Sync()
			MarkChanged(Row)
			View.Instance.InputBegan:Connect(function(Input: InputObject)
				if Input.UserInputType == Enum.UserInputType.MouseButton1 then
					OnSelect()
				end
			end)
			View.Label.InputBegan:Connect(function(Input: InputObject)
				if Input.UserInputType == Enum.UserInputType.MouseButton1 then
					local Focus = Row.Focus

					if Focus then
						Focus()
					end
				end
			end)
			InfoButton.Activated:Connect(function()
				OnSelect()
				Info.Toggle(Entry)
			end)
			RowsByKey[Key] = Row
			table.insert(Rows, Row)

			return Row
		end

		-- A card is expanded by its saved state, or while searching by whether it has matches.
		local function IsExpanded(Card: Card): boolean
			if Query == "" then
				return Open[Card.Section]
			end

			return if Card.SearchOpen ~= nil then Card.SearchOpen else Card.Matches > 0
		end

		local function Render()
			local Searching = Query ~= ""
			local Matching = 0

			for _, Card in Cards do
				for _, Row in Card.Rows do
					local Visible = not Searching or Row.Match

					Row.Shell.SetOpen(Visible)

					if Selected == Row and not (Visible and IsExpanded(Card)) then
						Select(nil)
					end
				end

				Matching += Card.Matches
				Card.View.Instance.Visible = not Searching or Card.Matches > 0
				Card.View.SetOpen(IsExpanded(Card))
				Card.Badge.Text = if Searching then `{Card.Matches}/{#Card.Rows}` else tostring(#Card.Rows)
			end

			Nothing.Instance.Visible = Searching and Matching == 0

			if Note then
				Note.Visible = not Searching
			end

			Context.SetCount(`{Matching}/{#Rows}`)
		end

		local function Filter(Next: string)
			Query = Next

			for _, Card in Cards do
				Card.SearchOpen = nil
				Card.Matches = 0

				for _, Row in Card.Rows do
					Row.Match = Text.Matches(`{Row.Entry.Label} {Row.Entry.Key}`, Query)
					Row.Text.Text = Text.Highlight(Row.Entry.Label, Query)
					Card.Matches += if Row.Match then 1 else 0
				end
			end

			Menu.Close()
			Render()
		end

		for Index, Group in Data.Sections do
			local Name = Builder.Create(Instance.new("TextLabel"), "Name")
			local Badge = Builder.Create(Instance.new("TextLabel"), "Badge")
			local CardRows: {Row} = {}
			local Shells: {Instance} = {}

			for _, Key in Group.Keys do
				local Row = BuildRow(Key)

				table.insert(CardRows, Row)
				table.insert(Shells, Row.Shell.Instance)
			end

			Name.Text = Group.Name

			local Built: Card? = nil

			local function OnToggle()
				local Card = Built

				if Card then
					if Query == "" then
						Open[Group] = not Open[Group]
					else
						Card.SearchOpen = not IsExpanded(Card)
					end

					Render()
				end
			end

			local View = Section.Create({Header = {Name, Badge}, Rows = Shells, Open = Open[Group], OnToggle = OnToggle})
			local Card = {Section = Group, View = View, Badge = Badge, Rows = CardRows, Matches = 0, SearchOpen = nil} :: Card

			Built = Card
			View.Instance.LayoutOrder = Index
			View.Instance.Parent = Stack
			View.Header.InputBegan:Connect(function(Input: InputObject)
				if Input.UserInputType == Enum.UserInputType.MouseButton1 then
					Claimed = true
				end
			end)
			table.insert(Cards, Card)
		end

		-- Clicking the page outside the rows and headers clears the selection.
		Area.InputBegan:Connect(function(Input: InputObject)
			if Input.UserInputType == Enum.UserInputType.MouseButton1 then
				task.defer(function()
					if not Claimed then
						Select(nil)
					end

					Claimed = false
				end)
			end
		end)

		local Connection = Settings:OnChanged(function(Key: string)
			local Row = RowsByKey[Key]

			if Row then
				Row.Sync()
				MarkChanged(Row)
				Info.Refresh(Row.Entry)
			end
		end)

		local function Destroy()
			Connection:Disconnect()
		end

		Nothing.Instance.LayoutOrder = #Data.Sections + 1
		Nothing.Instance.Parent = Stack

		if Note then
			Note.Parent = Stack
		end

		Filter("")

		return {Filter = Filter, Destroy = Destroy}
	end

	return {HasCreate = false, Mount = Mount}
end

return {
	Create = Create,
	Rules = Rules,
}
