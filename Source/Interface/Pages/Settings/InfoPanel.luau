--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Description strip under a settings page: slides open with a setting's rich description and its default, plus
        "Reset to default" while the value differs. Closes with its close button.
        OptionLabel names a choice the way the page's value cells and the default line both show it.
]]

local Builder = require("@Interface/Builder")
local Collapse = require("@Interface/Controls/Collapse")
local IconButton = require("@Interface/Controls/IconButton")
local Schema = require("@Settings/Schema")
local SettingsStore = require("@Settings/Store")
local Style = require("@Interface/Style")

export type InfoPanel = {
	Instance: Frame,
	Current: () -> Schema.Entry?,
	Toggle: (Entry: Schema.Entry) -> (),
	Hide: () -> (),
	-- Re-renders the panel when it shows Entry (after Entry's value changed).
	Refresh: (Entry: Schema.Entry) -> (),
}

local Rules = {
	{
		Selector = ".InfoPanel",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y},
		Rules = {
			{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder}},
			{Selector = "::UIPadding", Properties = {PaddingTop = UDim.new(0, 8)}},
			{Selector = ">.InfoLine", Properties = {Size = UDim2.new(1, 0, 0, 1), BackgroundTransparency = 0, BackgroundColor3 = "$Border"}},
			{
				Selector = ">.InfoBody",
				Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y},
				Rules = {
					{Selector = "::UIPadding", Properties = {PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 12), PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4)}},
					{
						Selector = "::UIListLayout",
						Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8)},
					},
					{Selector = ">.Icon", Properties = {Size = UDim2.fromOffset(16, 16)}},
					{
						Selector = ">.InfoColumn",
						Properties = {Size = UDim2.fromScale(0, 0), AutomaticSize = Enum.AutomaticSize.Y},
						Rules = {
							{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}},
							{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6)}},
							{
								Selector = ">.InfoText",
								Properties = {
									Size = UDim2.fromScale(1, 0),
									AutomaticSize = Enum.AutomaticSize.Y,
									RichText = true,
									TextWrapped = true,
									LineHeight = 1.25,
									TextColor3 = "$Soft",
									TextXAlignment = Enum.TextXAlignment.Left,
								},
							},
							{
								Selector = ">.InfoMeta",
								Properties = {Size = UDim2.new(1, 0, 0, 16)},
								Rules = {
									{
										Selector = "::UIListLayout",
										Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8)},
									},
									{Selector = ">.InfoDefault", Properties = {Size = UDim2.fromScale(0, 1), AutomaticSize = Enum.AutomaticSize.X, TextSize = 13, TextColor3 = "$Muted"}},
								},
							},
						},
					},
				},
			},
		},
	},
	{
		Selector = ".InfoPanel >.InfoBody >.IconButton",
		Priority = 2,
		Properties = {Size = UDim2.fromOffset(20, 20)},
		Rules = {{Selector = ">.Icon", Properties = {Size = UDim2.fromOffset(12, 12)}}},
	},
	{
		Selector = ".Link",
		Properties = {Size = UDim2.fromScale(0, 1), AutomaticSize = Enum.AutomaticSize.X, TextSize = 13, TextColor3 = "$Accent"},
		Transitions = {TextColor3 = "$Fast"},
	},
	{Selector = ".Link:Hover", Priority = 2, Properties = {TextColor3 = "$AccentHover"}},
} :: {Style.Rule}

-- The label of Entry's option Key, or Key as text when Entry has no such option.
local function OptionLabel(Entry: Schema.Entry, Key: Schema.Value): string
	local Options = Entry.Options

	if Options then
		for _, Option in Options do
			if Option.Key == Key then
				return Option.Label
			end
		end
	end

	return tostring(Key)
end

-- The default as the value cell would show it.
local function DefaultText(Entry: Schema.Entry): string
	local Default = Entry.Default

	if Default == nil then
		return "none"
	elseif Entry.Kind == "Boolean" then
		return if Default then "On" else "Off"
	end

	return OptionLabel(Entry, Default)
end

local function Create(Settings: SettingsStore.Store): InfoPanel
	local Text = Builder.Create(Instance.new("TextLabel"), "InfoText")
	local Default = Builder.Create(Instance.new("TextLabel"), "InfoDefault")
	local Reset = Builder.Create(Instance.new("TextButton"), "Link")
	local Body = Builder.Create(Instance.new("Frame"), "InfoBody", {
		Builder.Icon("Info"),
		Builder.Create(Instance.new("Frame"), "InfoColumn", {Text, Builder.Create(Instance.new("Frame"), "InfoMeta", {Default, Reset})}),
	})
	local Dock = Collapse.Create(Builder.Create(Instance.new("Frame"), "InfoPanel", {Builder.Create(Instance.new("Frame"), "InfoLine"), Body}), false)
	local Shown: Schema.Entry? = nil

	local function Hide()
		Shown = nil
		Dock.SetOpen(false)
	end

	local Close = IconButton.Create("Close", Hide)

	local function Show(Entry: Schema.Entry)
		Shown = Entry
		Text.Text = Entry.Description
		Default.Text = `Default: {DefaultText(Entry)}`
		Reset.Visible = Settings:Get(Entry.Key) ~= Entry.Default
		Dock.SetOpen(true)
	end

	local function Current(): Schema.Entry?
		return Shown
	end

	local function Toggle(Entry: Schema.Entry)
		if Shown == Entry then
			Hide()
		else
			Show(Entry)
		end
	end

	local function Refresh(Entry: Schema.Entry)
		if Shown == Entry then
			Show(Entry)
		end
	end

	Reset.Text = "Reset to default"
	Close.LayoutOrder = 3
	Close.Parent = Body
	Reset.Activated:Connect(function()
		local Entry = Shown

		if Entry then
			Settings:Set(Entry.Key, Entry.Default)
		end
	end)

	return {
		Instance = Dock.Instance,
		Current = Current,
		Toggle = Toggle,
		Hide = Hide,
		Refresh = Refresh,
	}
end

return {
	Create = Create,
	OptionLabel = OptionLabel,
	Rules = Rules,
}
