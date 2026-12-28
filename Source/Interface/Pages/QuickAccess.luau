--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Advanced > Quick-access: dotted expressions (math.random, string.sub, ...) grouped by library in collapsible
        sections, one settings-style row each: the editable expression, a toggle for putting the cursor inside the
        parentheses (with a preview of where it lands), and delete on hover. Create adds a new expression and focuses it.

    Design Notes:
        The page edits its own copy of the list and writes the whole list to the settings store after every accepted
        change; the store's copy is read again on every mount. Each row sits in its own Collapse so it can slide in when
        created and out when deleted. Rows are value rows whose label cell holds the expression input. Collapsed
        libraries live as long as the tab.
]]

local Builder = require("@Interface/Builder")
local Collapse = require("@Interface/Controls/Collapse")
local DeleteButton = require("@Interface/Controls/DeleteButton")
local EntryList = require("@Interface/EntryList")
local Page = require("@Interface/Page")
local Scroll = require("@Interface/Controls/Scroll")
local SettingsEntries = require("@Settings/Entries")
local Section = require("@Interface/Controls/Section")
local Style = require("@Interface/Style")
local Text = require("@Interface/Text")
local Toggle = require("@Interface/Controls/Toggle")
local Tooltip = require("@Interface/Controls/Tooltip")
local ValidatedInput = require("@Interface/Controls/ValidatedInput")
local ValueRow = require("@Interface/Controls/ValueRow")

type Item = {
	Expression: string,
	Parameters: boolean,
}

type Row = {
	Wrapper: Collapse.Collapse,
	Instance: Frame,
	Input: TextBox,
	Preview: TextLabel,
}

type Group = {
	View: Section.Section,
	Badge: TextLabel,
}

local NewExpression = "New.QuickAccess"
local NoItems = "No quick-access items. Use Create to add one."
local ExpressionProblem = "Use library.function, like math.clamp."

local Rules = {
	{
		Selector = ".QuickGroup",
		Priority = 2,
		Rules = {
			{
				Selector = ">.SectionHeader",
				Rules = {
					{Selector = "::UIPadding", Properties = {PaddingRight = UDim.new()}},
					{
						Selector = ">.HeaderValue",
						Properties = {Size = UDim2.fromScale(0.46, 1)},
						Rules = {
							{Selector = "::UISizeConstraint", Properties = {MinSize = Vector2.new(150, 0)}},
							{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 12)}},
							{
								Selector = "::UIListLayout",
								Properties = {
									FillDirection = Enum.FillDirection.Horizontal,
									VerticalAlignment = Enum.VerticalAlignment.Center,
									SortOrder = Enum.SortOrder.LayoutOrder,
								},
							},
							{
								Selector = ">.ColumnLabel",
								Properties = {Size = UDim2.fromScale(0, 1), TextSize = 12, TextColor3 = "$Muted", TextXAlignment = Enum.TextXAlignment.Left},
								Rules = {{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}}},
							},
							{Selector = ">.Badge", Properties = {Size = UDim2.fromScale(0, 1), AutomaticSize = Enum.AutomaticSize.X, TextColor3 = "$Muted"}},
						},
					},
				},
			},
		},
	},
	{
		Selector = ".QuickRow",
		Priority = 2,
		Rules = {
			{Selector = ">.Label", Rules = {{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(), PaddingRight = UDim.new()}}}},
			{
				Selector = ">.Value",
				Rules = {
					{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 4)}},
					{
						Selector = "::UIListLayout",
						Properties = {
							FillDirection = Enum.FillDirection.Horizontal,
							VerticalAlignment = Enum.VerticalAlignment.Center,
							SortOrder = Enum.SortOrder.LayoutOrder,
							Padding = UDim.new(0, 10),
						},
					},
					{
						Selector = ">.CursorPreview",
						Properties = {Size = UDim2.fromScale(0, 1), FontFace = "$Mono", TextSize = 13, TextColor3 = "$Muted", TextXAlignment = Enum.TextXAlignment.Left},
						Rules = {{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}}},
					},
					{Selector = ">.Delete", Properties = {Visible = false}},
				},
			},
		},
	},
	{Selector = ".QuickRow.Hovered", Priority = 3, Rules = {{Selector = ">.Value", Rules = {{Selector = ">.Delete", Properties = {Visible = true}}}}}},
} :: {Style.Rule}

local function Library(Item: Item): string
	return string.split(Item.Expression, ".")[1]
end

local function IsLibraryBefore(Left: string, Right: string): boolean
	return string.lower(Left) < string.lower(Right)
end

local function Create(): Page.Page
	local Collapsed: {[string]: boolean} = {}

	local function Mount(Host: GuiObject, Context: Page.Context): Page.Controller
		local Settings = Context.Settings
		local Items: {Item} = {}
		local Rows: {[Item]: Row} = {}
		local Groups: {[string]: Group} = {}
		local Query = ""

		for _, Entry in Settings.QuickAccess do
			table.insert(Items, {Expression = Entry.Expression, Parameters = Entry.Parameters})
		end

		-- Legacy rules: at least two identifier segments, unique (case-insensitive). Why Value cannot be Self's
		-- expression, "" when it can.
		local function Problem(Value: string, Self: Item): string
			local Trimmed = Text.Trim(Value)
			local Segments = string.split(Trimmed, ".")

			if #Segments < 2 then
				return ExpressionProblem
			end

			for _, Segment in Segments do
				if not string.find(Segment, "^[%a_][%w_]*$") then
					return ExpressionProblem
				end
			end

			for _, Other in Items do
				if Other ~= Self and string.lower(Other.Expression) == string.lower(Trimmed) then
					return `{Trimmed} is already in quick-access.`
				end
			end

			return ""
		end

		local function Save()
			local Entries: {SettingsEntries.QuickAccessEntry} = {}

			for _, Item in Items do
				table.insert(Entries, {Expression = Item.Expression, SearchKey = string.lower(Item.Expression), Parameters = Item.Parameters})
			end

			Settings:SetQuickAccess(Entries)
		end

		local List = EntryList({Host = Host, Context = Context, NoItems = NoItems, Icon = "QuickAccess", Save = Save})

		local function SyncPreview(Item: Item)
			local Preview = Rows[Item].Preview

			Preview.Text = if Item.Parameters then "(│)" else "()│"
			Tooltip.SetText(Preview, if Item.Parameters then "Cursor goes inside the parentheses" else "Cursor goes after the parentheses")
		end

		local function Update()
			local Shown = 0
			local Counts: {[string]: number} = {}

			for Item, Row in Rows do
				local Visible = Text.Matches(Item.Expression, Query)
				local Name = Library(Item)

				Row.Wrapper.Instance.Visible = Visible
				Counts[Name] = (Counts[Name] or 0) + if Visible then 1 else 0
			end

			for Name, Group in Groups do
				local Count = Counts[Name] or 0
				local Open = not Collapsed[Name]

				Group.View.Instance.Visible = Count > 0
				Group.View.SetOpen(Open)
				Group.Badge.Text = tostring(Count)
				Shown += Count
			end

			List.Summarize(Shown, #Items, #Items, Query)
		end

		local function BuildGroup(Name: string): Group
			local Label = Builder.Create(Instance.new("TextLabel"), "Name")
			local ColumnLabel = Builder.Create(Instance.new("TextLabel"), "ColumnLabel")
			local Badge = Builder.Create(Instance.new("TextLabel"), "Badge")

			local function OnToggle()
				Collapsed[Name] = not Collapsed[Name]
				Update()
			end

			local View = Section.Create({
				Header = {Label, Builder.Create(Instance.new("Frame"), "HeaderValue", {ColumnLabel, Badge})},
				Rows = {},
				Open = not Collapsed[Name],
				OnToggle = OnToggle,
			})

			Label.Text = Name
			ColumnLabel.Text = "Cursor in ( )"
			Builder.SetTag(View.Instance, "QuickGroup", true)
			View.Instance.Parent = List.Stack

			local Group = {View = View, Badge = Badge}

			Groups[Name] = Group

			return Group
		end

		-- Places every row in its library's section (sections sorted by name), creating and dropping sections as needed.
		-- Rows move before empty sections are dropped: destroying a section destroys what is still inside it.
		local function Arrange()
			local Names: {string} = {}

			for _, Item in Items do
				if not table.find(Names, Library(Item)) then
					table.insert(Names, Library(Item))
				end
			end

			table.sort(Names, IsLibraryBefore)

			for Index, Name in Names do
				local Group = Groups[Name] or BuildGroup(Name)

				Group.View.Instance.LayoutOrder = Index
			end

			for Index, Item in Items do
				local Wrapper = Rows[Item].Wrapper.Instance

				Wrapper.LayoutOrder = Index
				Wrapper.Parent = Groups[Library(Item)].View.Rows
			end

			for Name, Group in Groups do
				if not table.find(Names, Name) then
					Group.View.Instance:Destroy()
					Groups[Name] = nil
				end
			end
		end

		local function BuildRow(Item: Item, Open: boolean): Row
			local Preview = Builder.Create(Instance.new("TextLabel"), "CursorPreview")

			local function OnCommit(Value: string)
				if Value == Item.Expression then
					return
				end

				local Moved = string.split(Value, ".")[1] ~= Library(Item)

				Item.Expression = Value
				List.Save()

				if Moved then
					Arrange()
				end

				Update()

				if Moved then
					task.defer(Scroll.Reveal, List.Area, Rows[Item].Instance)
				end
			end

			local function Validate(Value: string): string
				return Problem(Value, Item)
			end

			local function OnToggle(Value: boolean)
				Item.Parameters = Value
				List.Save()
				SyncPreview(Item)
			end

			local function OnDelete()
				local Row = Rows[Item]

				Rows[Item] = nil
				List.Delete(Items, Item, Row.Wrapper, function()
					Arrange()
					Update()
				end)
				Update()
			end

			local Input = ValidatedInput.Create({
				Value = Item.Expression,
				Placeholder = "library.function",
				Tags = "ValueInput Code Expression",
				Validate = Validate,
				OnCommit = OnCommit,
			})
			local View = ValueRow.Build({Input}, {Toggle.Create(Item.Parameters, OnToggle).Instance, Preview, DeleteButton.Create(OnDelete)}, "QuickRow")
			local Row = {
				Wrapper = Collapse.Create(View, Open),
				Instance = View,
				Input = Input,
				Preview = Preview,
			}

			Rows[Item] = Row
			Tooltip.Attach(Preview, "")
			SyncPreview(Item)

			return Row
		end

		local function Filter(Next: string)
			Query = Next

			-- A search reveals matches inside collapsed sections.
			if Query ~= "" then
				table.clear(Collapsed)
			end

			Update()
		end

		-- First unused expression: New.QuickAccess, New.QuickAccess2, ... (case-insensitive).
		local function UniqueExpression(): string
			local Taken: {[string]: boolean} = {}

			for _, Item in Items do
				Taken[string.lower(Item.Expression)] = true
			end

			local Index = 1

			while true do
				local Expression = if Index == 1 then NewExpression else `{NewExpression}{Index}`

				if not Taken[string.lower(Expression)] then
					return Expression
				end

				Index += 1
			end
		end

		local function CreateItem()
			local Item = {Expression = UniqueExpression(), Parameters = true}

			table.insert(Items, Item)

			local Row = BuildRow(Item, false)

			Collapsed[Library(Item)] = nil
			List.Save()
			Arrange()
			Update()
			List.Enter(Row.Wrapper, Row.Instance, Row.Input)
		end

		for _, Item in Items do
			BuildRow(Item, true)
		end

		Arrange()
		Update()

		return {Filter = Filter, Create = CreateItem}
	end

	return {HasCreate = true, Mount = Mount}
end

return {
	Create = Create,
	Rules = Rules,
}
