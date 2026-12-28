--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        A small Script Editor look-alike painted with a theme palette: line numbers, a highlighted current line with a
        blinking caret, a selection, find and matching-word highlights, and error and warning marks, so every color a
        theme sets can be judged before applying it. Background colors ease to the new palette (Smooth).

    Design Notes:
        One label per line keeps every line exactly one row tall, so the current line highlight and the caret line up
        without depending on font line metrics. Tabs show as four spaces. Text is colored through RichText, since the
        style sheet owns every label's TextColor3.
]]

local TextService = game:GetService("TextService")

local Builder = require("@Interface/Builder")
local Motion = require("@Interface/Motion")
local Palettes = require("./Palettes")
local Style = require("@Interface/Style")
local Text = require("@Interface/Text")

export type Preview = {
	Instance: Frame,
	Paint: (Palette: Palettes.Palette) -> (),
	Destroy: () -> (),
}

-- {token, text, decoration?}; the "Caret" token marks the cursor on the current line.
type Piece = {string}

local LineHeight = 17
local FontSize = 12
local TextLeft = 10
local CurrentLine = 9
local BlinkSeconds = 0.5
local Indent = "    "

-- Preview token -> Studio palette key.
local Keys = {
	Text = "Text Color",
	Selection = "Selection Color",
	SelectionBackground = "Selection Background Color",
	Operator = "Operator Color",
	Number = "Number Color",
	String = "String Color",
	Comment = "Comment Color",
	Keyword = "Keyword Color",
	Error = "Error Color",
	Warning = "Warning Color",
	Find = "Find Selection Background Color",
	Match = "Matching Word Background Color",
	Builtin = "Built-in Function Color",
	Line = "Current Line Highlight Color",
	Method = "Method Color",
	Property = "Property Color",
	Nil = "\"nil\" Color",
	Bool = "Bool Color",
	Function = "\"function\" Color",
	Local = "\"local\" Color",
	Self = "\"self\" Color",
	Luau = "Luau Keyword Color",
	Name = "Function Name Color",
	Todo = "\"TODO\" Color",
	Bracket = "Bracket Color",
	Type = "TypeColor",
	Background = "Background Color",
}

local Source = {
	{{"Comment", "--!strict"}},
	{{"Comment", "-- "}, {"Todo", "TODO"}, {"Comment", ": cache one label per player"}},
	{
		{"Local", "local"},
		{"Text", " Players "},
		{"Operator", "="},
		{"Text", " "},
		{"Builtin", "game"},
		{"Operator", ":"},
		{"Method", "GetService"},
		{"Bracket", "("},
		{"String", "\"Players\""},
		{"Bracket", ")"},
	},
	{},
	{
		{"Luau", "const"},
		{"Text", " "},
		{"Function", "function"},
		{"Text", " "},
		{"Name", "BuildLabel"},
		{"Bracket", "("},
		{"Self", "self", "Warning"},
		{"Operator", ","},
		{"Text", " Count"},
		{"Operator", ":"},
		{"Text", " "},
		{"Type", "number"},
		{"Bracket", ")"},
		{"Operator", ":"},
		{"Text", " "},
		{"Type", "TextLabel"},
		{"Operator", "?"},
	},
	{
		{"Text", "\t"},
		{"Local", "local"},
		{"Text", " "},
		{"Text", "Label", "Selection"},
		{"Text", " "},
		{"Operator", "="},
		{"Text", " "},
		{"Builtin", "Instance"},
		{"Operator", "."},
		{"Builtin", "new"},
		{"Bracket", "("},
		{"String", "\"TextLabel\""},
		{"Bracket", ")"},
	},
	{
		{"Text", "\t"},
		{"Text", "Label", "Match"},
		{"Operator", "."},
		{"Property", "Text"},
		{"Text", " "},
		{"Operator", "="},
		{"Text", " "},
		{"String", "`Online: {"},
		{"Operator", "#"},
		{"Text", "Players", "Find"},
		{"Operator", ":"},
		{"Method", "GetPlayers"},
		{"Bracket", "()"},
		{"String", "}`"},
	},
	{
		{"Text", "\t"},
		{"Keyword", "if"},
		{"Text", " Count "},
		{"Operator", ">"},
		{"Text", " "},
		{"Number", "10"},
		{"Text", " "},
		{"Keyword", "and"},
		{"Text", " "},
		{"Bool", "true"},
		{"Text", " "},
		{"Keyword", "then"},
	},
	{{"Text", "\t\t"}, {"Keyword", "return"}, {"Text", " "}, {"Text", "Labl", "Error"}, {"Caret"}},
	{{"Text", "\t"}, {"Keyword", "end"}},
	{{"Text", "\t"}, {"Keyword", "return"}, {"Text", " "}, {"Nil", "nil"}},
	{{"Keyword", "end"}},
} :: {{Piece}}

local Rules = {
	{
		Selector = ".CodeView",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 0},
		Rules = {
			{Selector = "::UIListLayout", Properties = {SortOrder = Enum.SortOrder.LayoutOrder}},
			{Selector = "::UIPadding", Properties = {PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8)}},
		},
	},
	{
		Selector = ".CodeRow",
		Properties = {Size = UDim2.new(1, 0, 0, LineHeight)},
		Rules = {
			{Selector = "::UIListLayout", Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder}},
			{
				Selector = ">.CodeNumber",
				Properties = {
					Size = UDim2.new(0, 36, 1, 0),
					FontFace = "$Editor",
					TextSize = FontSize,
					RichText = true,
					TextTransparency = 0.55,
					TextXAlignment = Enum.TextXAlignment.Right,
				},
				Rules = {{Selector = "::UIPadding", Properties = {PaddingRight = UDim.new(0, 10)}}},
			},
			{
				Selector = ">.CodeText",
				Properties = {Size = UDim2.fromScale(0, 1), FontFace = "$Editor", TextSize = FontSize, RichText = true, TextXAlignment = Enum.TextXAlignment.Left},
				Rules = {
					{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}},
					{Selector = "::UIPadding", Properties = {PaddingLeft = UDim.new(0, TextLeft)}},
				},
			},
		},
	},
	{Selector = ".CodeCurrent", Priority = 2, Properties = {BackgroundTransparency = 0}},
	{
		Selector = ".CodeCaret",
		Properties = {AnchorPoint = Vector2.new(0, 0.5), Size = UDim2.fromOffset(1, 15), BackgroundTransparency = 0},
	},
} :: {Style.Rule}

local function Hex(Palette: Palettes.Palette, Token: string): string
	local Color = Palette[Keys[Token]] or Palette["Text Color"]

	return `#{Color3.fromHex(Color):ToHex()}`
end

local function Paint(Palette: Palettes.Palette, Line: {Piece}): string
	local Parts: {string} = {}

	for _, Piece in Line do
		local Token, Content, Decoration = Piece[1], Piece[2], Piece[3]

		if Token == "Caret" then
			continue
		end

		local Escaped = Text.Escape((string.gsub(Content, "\t", Indent)))
		local Painted = `<font color="{Hex(Palette, Token)}">{Escaped}</font>`

		if Decoration == "Selection" then
			Painted = `<mark color="{Hex(Palette, "SelectionBackground")}" transparency="0"><font color="{Hex(Palette, "Selection")}">{Escaped}</font></mark>`
		elseif Decoration == "Match" or Decoration == "Find" then
			Painted = `<mark color="{Hex(Palette, Decoration)}" transparency="0">{Painted}</mark>`
		elseif Decoration == "Error" or Decoration == "Warning" then
			Painted = `<u>{Painted}</u>`
		end

		table.insert(Parts, Painted)
	end

	return table.concat(Parts)
end

-- Plain text before the caret on the current line, to place the caret after it.
local function CaretPrefix(): string
	local Parts: {string} = {}

	for _, Piece in Source[CurrentLine] do
		if Piece[1] == "Caret" then
			break
		end

		table.insert(Parts, (string.gsub(Piece[2], "\t", Indent)))
	end

	return table.concat(Parts)
end

local function Create(): Preview
	local Numbers: {TextLabel} = {}
	local Lines: {TextLabel} = {}
	local Rows: {Instance} = {}
	local Caret = Builder.Create(Instance.new("Frame"), "CodeCaret")
	local Alive = true

	for Index in Source do
		local Number = Builder.Create(Instance.new("TextLabel"), "CodeNumber")
		local Line = Builder.Create(Instance.new("TextLabel"), if Index == CurrentLine then "CodeText CodeCurrent" else "CodeText")

		Numbers[Index] = Number
		Lines[Index] = Line
		table.insert(Rows, Builder.Create(Instance.new("Frame"), "CodeRow", {Number, Line}))
	end

	local View = Builder.Create(Instance.new("Frame"), "CodeView", Rows)
	local Current = Lines[CurrentLine]
	local Fade = Motion.Channel(View, Motion.Smooth)
	local LineFade = Motion.Channel(Current, Motion.Smooth)
	-- The line's padding also offsets its children, so only the text width is added.
	local CaretLeft = TextService:GetTextSize(CaretPrefix(), FontSize, Enum.Font.RobotoMono, Vector2.new(10000, LineHeight)).X
	local Painted = false

	local function PaintPalette(Palette: Palettes.Palette)
		local Background = Color3.fromHex(Palette["Background Color"])
		local Highlight = Color3.fromHex(Palette[Keys.Line] or Palette["Background Color"])
		local TextColor = Color3.fromHex(Palette["Text Color"])
		local NumberColor = TextColor:ToHex()

		for Index, Line in Lines do
			Line.Text = Paint(Palette, Source[Index])
			Numbers[Index].Text = `<font color="#{NumberColor}">{Index}</font>`
		end

		Caret.BackgroundColor3 = TextColor

		if Painted then
			Fade:To({BackgroundColor3 = Background})
			LineFade:To({BackgroundColor3 = Highlight})
		else
			Painted = true
			View.BackgroundColor3 = Background
			Current.BackgroundColor3 = Highlight
		end
	end

	local function Blink()
		if Alive then
			Caret.Visible = not Caret.Visible
			task.delay(BlinkSeconds, Blink)
		end
	end

	local function Destroy()
		Alive = false
		Fade:Destroy()
		LineFade:Destroy()
	end

	Caret.Position = UDim2.new(0, CaretLeft, 0.5, 0)
	Caret.Parent = Current
	task.delay(BlinkSeconds, Blink)

	return {
		Instance = View,
		Paint = PaintPalette,
		Destroy = Destroy,
	}
end

return {
	Create = Create,
	Rules = Rules,
}
