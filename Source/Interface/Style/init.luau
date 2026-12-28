--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Builds the widget's style sheet from declarative rules and keeps its tokens on Studio's current theme.
        Components declare their own rules (selectors over the tags Builder sets); this module only installs them,
        after base rules that give every element the mockup's defaults.

    Design Notes:
        SetStyleRules parents the rules it is given; a rule parented before the call is dropped from the list.
        Each theme is a token sheet. The main sheet derives from one of them through a StyleDerive, which is re-pointed
        when Studio's theme changes. Timing tokens (Fast, Smooth, Slow, Bounce) are Motion's TweenInfos, so styling
        transitions and TweenService animations share one set of timings.
        Base rules have the lowest priority so component rules always win over them.
        SetStyleRules renumbers its rules' Priority by list position, so the priorities are written after it: level
        times PriorityStride plus position, which keeps "later wins" within a level. A nested rule ranks by its
        top-level rule, so only top-level rules may set Priority.

    Owned State:
        The token sheets, main sheet and StyleLink it creates, and the Studio theme connection.
]]

local Motion = require("@Interface/Motion")
local Tokens = require("@self/Tokens")

local BasePriority = 0
local ComponentPriority = 1
-- More than the number of rules in the sheet, so a higher level always wins.
local PriorityStride = 100000

export type Rule = {
	Selector: string,
	Properties: {[string]: unknown}?,
	-- Property name (or "*" for all) -> TweenInfo or a timing token such as "$Fast".
	Transitions: {[string]: unknown}?,
	Priority: number?,
	Rules: {Rule}?,
}

export type Style = {
	Destroy: (Style) -> (),
}

type StyleData = Style & {
	Folder: Folder,
	Link: StyleLink,
	ThemeConnection: RBXScriptConnection,
}

-- Like the mockup's browser defaults: nothing has a background or border until a rule gives it one.
local BaseRules = {
	{Selector = "Frame", Properties = {BackgroundTransparency = 1, BorderSizePixel = 0}},
	{Selector = "ImageLabel", Properties = {BackgroundTransparency = 1, BorderSizePixel = 0}},
	{Selector = ".Icon", Properties = {ImageColor3 = "$Icon"}},
	{
		Selector = ".IconTurn",
		Rules = {{Selector = ">.Icon", Properties = {Size = UDim2.fromScale(1, 1), Rotation = 0}, Transitions = {Rotation = "$Fast"}}},
	},
	-- Pieces touching the corners of a bordered card. A card draws its border as its own border-colored background
	-- showing through a 1px padding, and the pieces at its corners round themselves 1px tighter, so each corner has
	-- one rounded edge over the border color: stacking two rounded backgrounds of the same shape lets the lower one's
	-- edge pixels show through the upper one's as a lighter fringe.
	{
		Selector = ".RoundTop",
		Rules = {{Selector = "::UICorner", Properties = {TopLeftRadius = "$RadiusInner", TopRightRadius = "$RadiusInner", BottomLeftRadius = UDim.new(), BottomRightRadius = UDim.new()}}},
	},
	{
		Selector = ".RoundBottom",
		Rules = {{Selector = "::UICorner", Properties = {TopLeftRadius = UDim.new(), TopRightRadius = UDim.new(), BottomLeftRadius = "$RadiusInner", BottomRightRadius = "$RadiusInner"}}},
	},
	{Selector = ".RoundTop.RoundBottom", Rules = {{Selector = "::UICorner", Properties = {TopLeftRadius = "$RadiusInner", TopRightRadius = "$RadiusInner", BottomLeftRadius = "$RadiusInner", BottomRightRadius = "$RadiusInner"}}}},
	{Selector = ".Icon.Colored", Priority = 1, Properties = {ImageColor3 = Color3.new(1, 1, 1)}},
	{Selector = "ImageButton", Properties = {BackgroundTransparency = 1, BorderSizePixel = 0, AutoButtonColor = false}},
	{Selector = "TextLabel", Properties = {BackgroundTransparency = 1, BorderSizePixel = 0, FontFace = "$Sans", TextSize = 14, TextColor3 = "$Text"}},
	{
		Selector = "TextButton",
		Properties = {BackgroundTransparency = 1, BorderSizePixel = 0, AutoButtonColor = false, FontFace = "$Sans", TextSize = 14, TextColor3 = "$Text"},
	},
	{
		Selector = "TextBox",
		Properties = {
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			FontFace = "$Sans",
			TextSize = 14,
			TextColor3 = "$Text",
			PlaceholderColor3 = "$Placeholder",
		},
	},
	{
		Selector = "ScrollingFrame",
		Properties = {
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			ScrollBarThickness = 6,
			ScrollBarImageColor3 = "$Thumb",
			VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar,
		},
	},
} :: {Rule}

local function BuildRule(Spec: Rule, Nested: boolean): StyleRule
	local Rule = Instance.new("StyleRule")

	Rule.Selector = Spec.Selector

	if Rule.SelectorError ~= "" then
		error(`Invalid style selector "{Spec.Selector}": {Rule.SelectorError}`)
	elseif Nested and Spec.Priority then
		error(`Nested style rule "{Spec.Selector}" sets Priority, which only a top-level rule can`)
	end

	local Properties = Spec.Properties

	if Properties then
		Rule:SetProperties(Properties)
	end

	local Transitions = Spec.Transitions

	if Transitions then
		Rule:SetPropertyTransitions(Transitions)
	end

	local Children = Spec.Rules

	if Children then
		local Built: {Instance} = {}

		for _, Child in Children do
			table.insert(Built, BuildRule(Child, true))
		end

		Rule:SetStyleRules(Built)
	end

	return Rule
end

local function BuildTokenSheet(Name: string, Colors: Tokens.Palette, Parent: Instance): StyleSheet
	local Sheet = Instance.new("StyleSheet")

	Sheet.Name = Name

	for Token, Value in Tokens.Shared do
		Sheet:SetAttribute(Token, Value)
	end

	for Token, Value in Colors do
		Sheet:SetAttribute(Token, Value)
	end

	for Token, Value in Tokens.Images[Name] do
		Sheet:SetAttribute(Token, Value)
	end

	Sheet:SetAttribute("Fast", Motion.Fast)
	Sheet:SetAttribute("Smooth", Motion.Smooth)
	Sheet:SetAttribute("Slow", Motion.Slow)
	Sheet:SetAttribute("Bounce", Motion.Bounce)
	Sheet.Parent = Parent

	return Sheet
end

local function Destroy(self: Style)
	local Data = self :: StyleData

	Data.ThemeConnection:Disconnect()
	Data.Link:Destroy()
	Data.Folder:Destroy()
end

-- Styles Root's tree with the base rules followed by Rules (in order), and follows Studio's theme until destroyed.
local function Create(Root: Instance, Rules: {Rule}): Style
	local Studio = settings().Studio
	local Folder = Instance.new("Folder")
	local Sheet = Instance.new("StyleSheet")
	local Derive = Instance.new("StyleDerive")
	local Link = Instance.new("StyleLink")
	local Built: {Instance} = {}
	local Levels: {number} = {}

	Folder.Name = "Style"
	Folder.Parent = Root

	local Dark = BuildTokenSheet("Dark", Tokens.Dark, Folder)
	local Light = BuildTokenSheet("Light", Tokens.Light, Folder)

	local function FollowStudioTheme()
		Derive.StyleSheet = if Studio.Theme.Name == "Light" then Light else Dark
	end

	FollowStudioTheme()
	Derive.Parent = Sheet

	for _, Spec in BaseRules do
		table.insert(Built, BuildRule(Spec, false))
		table.insert(Levels, Spec.Priority or BasePriority)
	end

	for _, Spec in Rules do
		table.insert(Built, BuildRule(Spec, false))
		table.insert(Levels, Spec.Priority or ComponentPriority)
	end

	Sheet:SetStyleRules(Built)

	for Index, Rule in Built do
		(Rule :: StyleRule).Priority = Levels[Index] * PriorityStride + Index
	end

	Sheet.Name = "Main"
	Sheet.Parent = Folder
	Link.StyleSheet = Sheet
	Link.Parent = Root

	return {
		Folder = Folder,
		Link = Link,
		ThemeConnection = Studio.ThemeChanged:Connect(FollowStudioTheme),
		Destroy = Destroy,
	}
end

return Create
