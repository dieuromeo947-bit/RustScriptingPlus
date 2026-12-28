--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        The widget's window: sidebar, divider, and the body with the toolbar (search bar, page actions, Create) over the
        page host; the search bar shows for pages that filter, and the toolbar only while it holds something.
        Opening a tab swaps the page: the new one slides in (Slow) from the side of the tab it came from.

    Design Notes:
        A new page takes a few frames to lay itself out (sizes that follow other sizes settle a frame later), so a
        page switch shows a veil in the window's color over the pages, swaps the page at once, and after SettleFrames
        hides the veil and slides the new page in. The veil's color is styled, so it is shown and hidden by Visible
        (a style rule would override a transparency set on it). Only the shown page exists.
        A page is mounted before its host joins the window, so it is built off the live tree. While it slides in, its
        collapsing sections take their sizes at once (see Collapse.Settle) rather than growing in.
        The search box is reset on every page change and its text goes to the shown page's filter; Create clears it too.

    Owned State:
        The window, the shown page and its controller.
]]

local Builder = require("@Interface/Builder")
local Button = require("@Interface/Controls/Button")
local Collapse = require("@Interface/Controls/Collapse")
local Menu = require("@Interface/Controls/Menu")
local Motion = require("@Interface/Motion")
local Page = require("@Interface/Page")
local SearchBar = require("@self/SearchBar")
local SettingsStore = require("@Settings/Store")
local Sidebar = require("@self/Sidebar")
local Style = require("@Interface/Style")
local Tooltip = require("@Interface/Controls/Tooltip")

export type Shell = {
	Instance: Frame,
	Destroy: () -> (),
}

type Shown = {
	Tab: Page.Tab,
	Host: Frame,
	Slide: Motion.Channel,
	Controller: Page.Controller,
}

local EntryLimit = 50
local NarrowWidth = 600
local EnterOffset = 24
-- Frames a new page takes to lay itself out, under the veil.
local SettleFrames = 3

local Rules = {
	{
		Selector = ".Window",
		Properties = {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 0, BackgroundColor3 = "$Base"},
		Rules = {{Selector = "::UIListLayout", Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder}}},
	},
	{
		Selector = ".Split",
		Properties = {Size = UDim2.new(0, 11, 1, 0)},
		Rules = {{Selector = ">.Line", Properties = {Position = UDim2.fromOffset(3, 8), Size = UDim2.new(0, 1, 1, -16), BackgroundTransparency = 0, BackgroundColor3 = "$Border"}}},
	},
	{
		Selector = ".Body",
		Properties = {Size = UDim2.fromScale(0, 1)},
		Rules = {
			{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}},
			{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6)}},
			{Selector = "::UIPadding", Properties = {PaddingTop = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8)}},
		},
	},
	{
		Selector = ".Toolbar",
		Priority = 2,
		Properties = {Size = UDim2.new(1, 0, 0, 28)},
		Rules = {
			{Selector = "::UIListLayout", Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6)}},
			{Selector = ">.Button", Properties = {Size = UDim2.fromScale(0, 1)}, Rules = {{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(0, 8)}}}},
		},
	},
	{
		Selector = ".Actions",
		Properties = {Size = UDim2.fromScale(0, 1), AutomaticSize = Enum.AutomaticSize.X},
		Rules = {{Selector = "::UIListLayout", Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder}}},
	},
	{
		Selector = ".Pages",
		Properties = {Size = UDim2.fromScale(1, 0), ClipsDescendants = true},
		Rules = {{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}}},
	},
	{Selector = ".Page", Properties = {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0}},
	{
		Selector = ".PageVeil",
		Properties = {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 0, BackgroundColor3 = "$Base", BorderSizePixel = 0, ZIndex = 2},
	},
} :: {Style.Rule}

for _, Group in {SearchBar.Rules, Sidebar.Rules} do
	table.move(Group, 1, #Group, #Rules + 1, Rules)
end

local function Create(Groups: {Page.Group}, Settings: SettingsStore.Store): Shell
	local Tabs: {Page.Tab} = {}
	local Actions = Builder.Create(Instance.new("Frame"), "Actions")
	local Veil = Builder.Create(Instance.new("Frame"), "PageVeil")
	local Pages = Builder.Create(Instance.new("Frame"), "Pages", {Veil})
	local Current: Shown? = nil
	-- Counts page switches (and the shell's destruction), so a reveal still waiting for its page to settle is dropped
	-- once another page opens.
	local Switches = 0

	for _, Group in Groups do
		table.move(Group.Tabs, 1, #Group.Tabs, #Tabs + 1, Tabs)
	end

	-- The search text the current page last filtered by.
	local Query = ""

	local Search = SearchBar.Create(function(Next: string)
		Query = Next

		if Current then
			local Filter = Current.Controller.Filter

			if Filter then
				Filter(Next)
			end
		end
	end)

	-- A new entry rarely matches the search, so Create clears it first: the entry and the list then agree.
	local CreateButton = Button.Create("Create", "Default", function()
		if Current then
			local OnCreate = Current.Controller.Create

			if OnCreate then
				if Query ~= "" then
					Query = ""
					Search.Reset()

					local Filter = Current.Controller.Filter

					if Filter then
						Filter("")
					end
				end

				OnCreate()
			end
		end
	end, "Plus")

	local Toolbar = Builder.Create(Instance.new("Frame"), "Toolbar", {Search.Instance, Actions, CreateButton})

	-- The toolbar shows while it holds anything: the search bar, page actions, or Create.
	local function SyncToolbar()
		Toolbar.Visible = Search.Instance.Visible or Actions.Visible or CreateButton.Visible
	end

	local function SetActions(Children: {Instance})
		Actions:ClearAllChildren()
		Builder.Create(Actions, "", Children)
		Actions.Visible = #Children > 0
		SyncToolbar()
	end

	local function SetCreateUsage(Used: number)
		local Full = Used >= EntryLimit

		CreateButton.Interactable = not Full
		Tooltip.SetText(CreateButton, if Full then `Limit reached: {EntryLimit} entries` else `{Used} of {EntryLimit} entries used`)
	end

	local function Leave(Leaving: Shown)
		local OnDestroy = Leaving.Controller.Destroy

		if OnDestroy then
			OnDestroy()
		end

		Leaving.Slide:Destroy()
		Leaving.Host:Destroy()
	end

	local Bar: Sidebar.Sidebar

	local function RefreshBadges()
		Bar.RefreshBadges()
	end

	local Context = {
		Settings = Settings,
		SetCount = Search.SetCount,
		SetActions = SetActions,
		SetCreateUsage = SetCreateUsage,
		RefreshBadges = RefreshBadges,
	}

	local function Open(Tab: Page.Tab)
		local Previous = Current

		if Previous and Previous.Tab == Tab then
			return
		end

		local Forward = not Previous or (table.find(Tabs, Tab) or 0) > (table.find(Tabs, Previous.Tab) or 0)
		local Host = Builder.Create(Instance.new("Frame"), "Page")
		local Slide = Motion.Channel(Host, Motion.Slow, {Shown = {Position = UDim2.new()}})

		Menu.Close()
		Current = nil

		if Previous then
			Leave(Previous)
		end

		Bar.Select(Tab.Id)
		SetActions({})
		Search.SetPlaceholder(`Search {Tab.SearchLabel or string.lower(Tab.Name)}...`)
		Query = ""
		Search.Reset()
		CreateButton.Visible = Tab.Page.HasCreate
		CreateButton.Interactable = true
		Tooltip.SetText(CreateButton, "")
		Host.Position = UDim2.fromOffset(if Forward then EnterOffset else -EnterOffset, 0)

		local Controller = Tab.Page.Mount(Host, Context)

		Current = {Tab = Tab, Host = Host, Slide = Slide, Controller = Controller}
		Search.Instance.Visible = Controller.Filter ~= nil
		SyncToolbar()
		Collapse.Settle(Host, Motion.Slow.Time)
		Host.Parent = Pages
		Veil.Visible = true
		Switches += 1

		local Switch = Switches

		task.spawn(function()
			for _ = 1, SettleFrames do
				task.wait()
			end

			if Switch == Switches then
				Veil.Visible = false
				Slide:Play("Shown")
			end
		end)
	end

	Bar = Sidebar.Create(Groups, Open)

	local Window = Builder.Create(Instance.new("Frame"), "Window", {
		Bar.Instance,
		Builder.Create(Instance.new("Frame"), "Split", {Builder.Create(Instance.new("Frame"), "Line")}),
		Builder.Create(Instance.new("Frame"), "Body", {
			Toolbar,
			Pages,
		}),
	})

	local function Destroy()
		if Current then
			local OnDestroy = Current.Controller.Destroy

			if OnDestroy then
				OnDestroy()
			end

			Current.Slide:Destroy()
			Current = nil
		end

		-- A reveal still waiting must not play on the destroyed page.
		Switches += 1
		Menu.Close()
	end

	Tooltip.Attach(CreateButton, "")
	Actions.Visible = false
	Window:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		local Width = Window.AbsoluteSize.X

		if Width > 0 then
			Bar.SetNarrow(Width < NarrowWidth)
		end
	end)
	Open(Tabs[1])

	return {
		Instance = Window,
		Destroy = Destroy,
	}
end

return {
	Create = Create,
	Rules = Rules,
}
