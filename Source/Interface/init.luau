--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Builds the settings widget: its button on the plugin's toolbar, the window with every page, the overlay layer
        for floating controls, and the style sheet that styles all of it.

    Owned State:
        The widget, toolbar button, shell and style it creates.

    Side Effects:
        Pages write accepted values through the shared settings store.
]]

local Builder = require("@self/Builder")
local Controls = require("@self/Controls")
local Icons = require("@self/Icons")
local Overlay = require("@self/Controls/Overlay")
local Page = require("@self/Page")
local SettingLayout = require("@self/Pages/Settings/Layout")
local SettingsPage = require("@self/Pages/Settings")
local SettingsStore = require("@Settings/Store")
local Shell = require("@self/Shell")
local CustomServicesPage = require("@self/Pages/CustomServices")
local QuickAccessPage = require("@self/Pages/QuickAccess")
local SnippetsPage = require("@self/Pages/Snippets")
local CustomDefinitionsPage = require("@self/Pages/CustomDefinitions")
local AboutPage = require("@self/Pages/About")
local Style = require("@self/Style")
local ThemesPage = require("@self/Pages/Themes")

export type Controller = {
	Destroy: (Controller) -> (),
}

type ControllerData = Controller & {
	Widget: DockWidgetPluginGui,
	Button: PluginToolbarButton,
	Shell: Shell.Shell,
	Style: Style.Style,
}

local RootRules = {
	{Selector = ".Root", Properties = {Size = UDim2.fromScale(1, 1)}},
	{Selector = ".Layer", Properties = {Size = UDim2.fromScale(1, 1), ZIndex = 10}},
} :: {Style.Rule}

local function Destroy(self: Controller)
	local Data = self :: ControllerData

	Data.Shell.Destroy()
	Data.Style:Destroy()
	Overlay.SetLayer(nil)
	Data.Button:Destroy()
	Data.Widget:Destroy()
end

-- Setting tabs search as "Search <name> settings...".
local function SettingTab(Data: SettingLayout.Page): Page.Tab
	return {
		Id = Data.Id,
		Name = Data.Name,
		Tip = Data.Tip,
		SearchLabel = `{string.lower((string.gsub(Data.Name, "s$", "")))} settings`,
		Page = SettingsPage.Create(Data),
	}
end

local function Build(Plugin: Plugin, Toolbar: PluginToolbar, Settings: SettingsStore.Store): Controller
	local WidgetInfo = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 720, 560, 360, 360)
	local Button = Toolbar:CreateButton("Settings", "Open the Scripting+ settings.", Icons.Images.Plugin)
	local Widget = Plugin:CreateDockWidgetPluginGuiAsync("ScriptingPlusV2Settings", WidgetInfo)
	local Layer = Builder.Create(Instance.new("Frame"), "Layer")
	local Rules: {Style.Rule} = {}
	local SettingTabs: {Page.Tab} = {}

	local function QuickAccessBadge(): string
		return tostring(#Settings.QuickAccess)
	end

	local function CustomServicesBadge(): string
		return tostring(#Settings.CustomServices)
	end

	local function SnippetsBadge(): string
		return tostring(#Settings.Snippets)
	end

	local function CustomDefinitionsBadge(): string
		return tostring(#Settings.Definitions.List)
	end

	for _, Group in {
		Controls,
		Shell.Rules,
		SettingsPage.Rules,
		ThemesPage.Rules,
		QuickAccessPage.Rules,
		CustomServicesPage.Rules,
		SnippetsPage.Rules,
		CustomDefinitionsPage.Rules,
		AboutPage.Rules,
		RootRules,
	} do
		table.move(Group, 1, #Group, #Rules + 1, Rules)
	end

	for _, Data in SettingLayout.AutoComplete do
		table.insert(SettingTabs, SettingTab(Data))
	end

	Overlay.SetLayer(Layer)

	local Window = Shell.Create({
		{Caption = "Auto-complete", Tabs = SettingTabs},
		{
			Caption = "Settings",
			Tabs = {
				{Id = "Themes", Name = "Themes", Tip = "Full of VSCode code editor themes", Page = ThemesPage.Create()},
				SettingTab(SettingLayout.Formatter),
			},
		},
		{
			Caption = "Advanced",
			Tabs = {
				{
					Id = "QuickAccess",
					Name = "Quick-access",
					Tip = "Create customizable quick-access items",
					Page = QuickAccessPage.Create(),
					Badge = QuickAccessBadge,
				},
				{
					Id = "CustomServices",
					Name = "Custom services",
					Tip = "Set service filtering, overrides, and recognitions",
					Page = CustomServicesPage.Create(),
					Badge = CustomServicesBadge,
				},
				{Id = "Snippets", Name = "Snippets", Tip = "Manage reusable code snippets", Page = SnippetsPage.Create(), Badge = SnippetsBadge},
				{
					Id = "CustomDefinitions",
					Name = "Custom definitions",
					Tip = "Create customizable definitions for auto-complete",
					Page = CustomDefinitionsPage.Create(),
					Badge = CustomDefinitionsBadge,
				},
			},
		},
		{
			Caption = "Scripting+",
			Tabs = {{Id = "About", Name = "About", Tip = "Version, license, and resetting to defaults", Page = AboutPage.Create()}},
		},
	}, Settings)
	local Root = Builder.Create(Instance.new("Frame"), "Root", {Window.Instance, Layer})
	local Styling = Style(Root, Rules)

	Button.ClickableWhenViewportHidden = true
	Widget.Title = "Scripting+"
	Widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	Root.Parent = Widget
	Button.Click:Connect(function()
		Widget.Enabled = not Widget.Enabled
	end)
	Widget:GetPropertyChangedSignal("Enabled"):Connect(function()
		Button:SetActive(Widget.Enabled)
	end)

	return {
		Widget = Widget,
		Button = Button,
		Shell = Window,
		Style = Styling,
		Destroy = Destroy,
	}
end

return Build
