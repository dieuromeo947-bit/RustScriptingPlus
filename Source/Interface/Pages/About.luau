--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        The About tab: Scripting+ with its version and a few words from the author, then the license, the AI
        disclosure and the DevForum thread as label/value rows, and a danger zone whose button resets every setting
        and list to its default (after a confirmation dialog). It has no search.

    Design Notes:
        Plugins cannot open a browser, so the DevForum link is a read-only box whose text is selected on focus, ready
        to copy.
]]

local Builder = require("@Interface/Builder")
local Button = require("@Interface/Controls/Button")
local Modal = require("@Interface/Controls/Modal")
local Page = require("@Interface/Page")
local Scroll = require("@Interface/Controls/Scroll")
local Style = require("@Interface/Style")
local Tooltip = require("@Interface/Controls/Tooltip")

local Version = "2.0.0"
local DevForumUrl = "https://devforum.roblox.com/t/4679477"
local LabelWidth = 110

local Introduction = {
	"Scripting+ is a free, customizable, and easy to use plugin that you might not believe is actually free.",
	"Thank you to everyone who has been using it! The project originally started as Completo in August 2025 and was remade in June 2026. It started as one of my hobby projects, and I've put a lot of time and passion into building it. Even though I've already found success on Roblox, I still enjoy working on projects like this simply because I love what I do.",
	"I hope you enjoy using Scripting+ as much as I enjoy building it. Scripting+ 2.0 is a big step forward, and there's still so much more to come.",
}

local License = "Mozilla Public License 2.0. Free to use, modify and share; changes to its files stay under the same license when shared."
local Disclosure = "Scripting+ is developed with AI assistance, mainly for optimizations and architecture. Every change is reviewed, tested and maintained by the author."

local Rules = {
	{
		Selector = ".About",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y},
		Rules = {
			{Selector = "::UIPadding", Properties = {PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 2), PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6)}},
			{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 18)}},
		},
	},
	{
		Selector = ".AboutHeader",
		Properties = {Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 1},
		Rules = {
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
				Selector = ">.AboutName",
				Properties = {Size = UDim2.fromScale(0, 1), AutomaticSize = Enum.AutomaticSize.X, FontFace = "$SansSemibold", TextSize = 24, TextColor3 = "$Emphasis"},
			},
			{Selector = ">.Icon", Properties = {Size = UDim2.fromOffset(32, 32), LayoutOrder = 0}},
			{
				Selector = ">.AboutVersion",
				Properties = {
					Size = UDim2.fromOffset(0, 20),
					AutomaticSize = Enum.AutomaticSize.X,
					BackgroundTransparency = 0,
					BackgroundColor3 = "$Surface",
					TextSize = 12,
					TextColor3 = "$Muted",
				},
				Rules = {
					{Selector = "::UICorner", Properties = {CornerRadius = UDim.new(0, 10)}},
					{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8)}},
				},
			},
		},
	},
	{
		Selector = ".AboutIntro",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2},
		Rules = {
			{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 10)}},
			{
				Selector = ">.AboutParagraph",
				Properties = {
					Size = UDim2.fromScale(1, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					TextWrapped = true,
					LineHeight = 1.3,
					TextColor3 = "$Soft",
					TextXAlignment = Enum.TextXAlignment.Left,
				},
			},
		},
	},
	{
		Selector = ".AboutRows",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3},
		Rules = {{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 10)}}},
	},
	{
		Selector = ".AboutRow",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y},
		Rules = {
			{Selector = "::UIListLayout", Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder}},
			{Selector = ">.AboutLabel", Properties = {Size = UDim2.fromOffset(LabelWidth, 26), TextColor3 = "$Muted", TextXAlignment = Enum.TextXAlignment.Left}},
			{
				Selector = ">.AboutValue",
				Properties = {
					Size = UDim2.fromScale(0, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					TextWrapped = true,
					LineHeight = 1.3,
					TextXAlignment = Enum.TextXAlignment.Left,
				},
				Rules = {
					{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}},
					-- Puts the first line level with the label, which is centred in 26px.
					{Selector = "::UIPadding", Properties = {PaddingTop = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4)}},
				},
			},
			{
				Selector = ">.AboutLink",
				Properties = {
					Size = UDim2.fromOffset(0, 26),
					BackgroundTransparency = 0,
					BackgroundColor3 = "$Field",
					TextColor3 = "$Accent",
					TextSize = 13,
					TextEditable = false,
					ClearTextOnFocus = false,
					TextTruncate = Enum.TextTruncate.AtEnd,
					TextXAlignment = Enum.TextXAlignment.Left,
				},
				Rules = {
					{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}},
					{Selector = "::UICorner", Properties = {CornerRadius = "$Radius"}},
					{Selector = "::UIStroke", Properties = {Color = "$Border", ApplyStrokeMode = Enum.ApplyStrokeMode.Border}},
					{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8)}},
				},
			},
		},
	},
	{
		Selector = ".DangerZone",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 4},
		Rules = {
			{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8)}},
			{
				Selector = ">.DangerCaption",
				Properties = {
					Size = UDim2.new(1, 0, 0, 16),
					LayoutOrder = 1,
					FontFace = "$SansSemibold",
					TextSize = 12,
					TextColor3 = "$Danger",
					TextXAlignment = Enum.TextXAlignment.Left,
				},
			},
		},
	},
	{
		Selector = ".DangerBox",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2},
		Rules = {
			{Selector = "::UICorner", Properties = {CornerRadius = UDim.new(0, 6)}},
			{Selector = "::UIStroke", Properties = {Color = "$Danger", Transparency = 0.6, ApplyStrokeMode = Enum.ApplyStrokeMode.Border}},
			{Selector = "::UIPadding", Properties = {PaddingTop = UDim.new(0, 12), PaddingBottom = UDim.new(0, 12), PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 12)}},
			{
				Selector = "::UIListLayout",
				Properties = {
					FillDirection = Enum.FillDirection.Horizontal,
					VerticalAlignment = Enum.VerticalAlignment.Center,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 12),
				},
			},
			{
				Selector = ">.DangerText",
				Properties = {Size = UDim2.fromScale(0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1},
				Rules = {
					{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}},
					{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 4)}},
					{
						Selector = ">.DangerTitle",
						Properties = {Size = UDim2.new(1, 0, 0, 20), FontFace = "$SansSemibold", TextSize = 15, TextXAlignment = Enum.TextXAlignment.Left},
					},
					{
						Selector = ">.DangerDescription",
						Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true, TextColor3 = "$Muted", TextXAlignment = Enum.TextXAlignment.Left},
					},
				},
			},
			{Selector = ">.Button", Properties = {Size = UDim2.fromOffset(0, 30), LayoutOrder = 2}},
		},
	},
	{
		Selector = ".DialogText",
		Properties = {
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			TextWrapped = true,
			LineHeight = 1.25,
			TextColor3 = "$Soft",
			TextXAlignment = Enum.TextXAlignment.Left,
		},
	},
} :: {Style.Rule}

local function Label(Class: string, Content: string, Order: number): TextLabel
	local Created = Builder.Create(Instance.new("TextLabel"), Class)

	Created.Text = Content
	Created.LayoutOrder = Order

	return Created
end

-- A row showing Value beside the label Name.
local function Row(Name: string, Value: GuiObject, Order: number): Frame
	local Created = Builder.Create(Instance.new("Frame"), "AboutRow", {Label("AboutLabel", Name, 1), Value})

	Value.LayoutOrder = 2
	Created.LayoutOrder = Order

	return Created
end

-- The read-only DevForum link, selected whole when clicked.
local function BuildLink(): TextBox
	local Link = Builder.Create(Instance.new("TextBox"), "AboutLink")

	Link.Text = DevForumUrl
	Link.Focused:Connect(function()
		Link.SelectionStart = 1
		Link.CursorPosition = #Link.Text + 1
	end)
	Tooltip.Attach(Link, "Click to select, then copy (Ctrl+C)")

	return Link
end

local function BuildIntroduction(): Frame
	local Paragraphs: {Instance} = {}

	for Index, Paragraph in Introduction do
		table.insert(Paragraphs, Label("AboutParagraph", Paragraph, Index))
	end

	return Builder.Create(Instance.new("Frame"), "AboutIntro", Paragraphs)
end

-- Asks before resetting; Confirm runs on "Reset all".
local function ConfirmReset(Confirm: () -> ())
	Modal.Open(function(Dialog: Frame, Close: () -> ())
		local function Reset()
			Close()
			Confirm()
		end

		local Buttons = Builder.Create(Instance.new("Frame"), "DialogButtons", {Button.Create("Cancel", "Default", Close), Button.Create("Reset all", "Danger", Reset)})

		Buttons.LayoutOrder = 3
		Builder.Create(Dialog, "", {
			Label("DialogTitle", "Reset all settings?", 1),
			Label("DialogText", "Every setting and every list (quick-access items, custom services, snippets and custom definitions) goes back to its default. This cannot be undone.", 2),
			Buttons,
		})
	end)
end

-- The danger zone: resetting every setting and list, after confirming.
local function BuildDangerZone(Context: Page.Context): Frame
	local ResetButton = Button.Create("Reset all", "Danger", function()
		ConfirmReset(function()
			Context.Settings:Reset()
			Context.RefreshBadges()
		end)
	end)

	return Builder.Create(Instance.new("Frame"), "DangerZone", {
		Label("DangerCaption", "DANGER ZONE", 1),
		Builder.Create(Instance.new("Frame"), "DangerBox", {
			Builder.Create(Instance.new("Frame"), "DangerText", {
				Label("DangerTitle", "Reset all settings", 1),
				Label("DangerDescription", "Restore settings and custom lists to their defaults.", 2),
			}),
			ResetButton,
		}),
	})
end

local function Create(): Page.Page
	local function Mount(Host: GuiObject, Context: Page.Context): Page.Controller
		local Content = Builder.Create(Instance.new("Frame"), "About", {
			Builder.Create(Instance.new("Frame"), "AboutHeader", {Builder.Icon("AboutLogo"), Label("AboutName", "Scripting+", 1), Label("AboutVersion", `v{Version}`, 2)}),
			BuildIntroduction(),
			Builder.Create(Instance.new("Frame"), "AboutRows", {
				Row("License", Label("AboutValue", License, 0), 1),
				Row("AI disclosure", Label("AboutValue", Disclosure, 0), 2),
				Row("DevForum", BuildLink(), 3),
			}),
			BuildDangerZone(Context),
		})

		Builder.Create(Host, "", {Scroll.Create({Content}).Instance})

		return {}
	end

	return {HasCreate = false, Mount = Mount}
end

return {
	Create = Create,
	Rules = Rules,
}
