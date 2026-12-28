--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Inline Luau editor for snippet source: line numbers, syntax colors, and Enter keeping the current line's
        indentation (one level deeper after a line that opens a block). It grows with its content, so the page scrolls
        rather than the editor; long lines scroll sideways, following the caret. OnChange runs on every edit.
        It looks like Studio's script editor: its colors (see Syntax), a blinking caret, the caret's line highlighted
        and indentation guides.

    Design Notes:
        The text box's own text is invisible; a RichText copy of it is drawn underneath with the colors. Both use the
        same font, size, line height and padding, so the copy lines up with the caret and selection.
        An invisible text box draws no caret either, so the caret is a frame placed by measuring the caret line's text
        before it with a hidden label in the same font (tabs have a fixed width, so measuring is exact); guides are
        placed the same way, and rebuilt only when the lines' indentation changes.
        The caret and line highlight start hidden in code, not in their rules: a rule's Visible = false would win over
        code setting Visible back to its default true.
        Everything repaints when Studio's editor colors may have changed, since they are literal colors.
]]

local Builder = require("@Interface/Builder")
local Style = require("@Interface/Style")
local Syntax = require("@Interface/Syntax")
local Text = require("@Interface/Text")

export type Options = {
	Value: string,
	Placeholder: string,
	OnChange: (Source: string) -> (),
}

local MinHeight = 92
local FontSize = 13
local LineSpacing = 1.2
-- Distance between the tops of two lines.
local Pitch = FontSize * LineSpacing
local PadLeft = 12
local PadTop = 8
local BlinkSeconds = 0.53
local TextPadding = {PaddingLeft = UDim.new(0, PadLeft), PaddingRight = UDim.new(0, 12), PaddingTop = UDim.new(0, PadTop), PaddingBottom = UDim.new(0, 8)}

-- Lines ending like these open a block, so the next line is indented one level deeper.
local BlockOpeners = {"%f[%w]do%s*$", "%f[%w]then%s*$", "%f[%w]else%s*$", "%f[%w]repeat%s*$", "%f[%w]function%f[%W].*%)%s*$", "[{%(]%s*$"}

local Rules = {
	-- Sized by its code: the gutter, line and code area stretch to the tallest of them (each at least MinHeight)
	-- instead of filling the editor, as a child sized by scale inside an automatic size grows without end.
	{
		Selector = ".CodeEditor",
		Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 0, BackgroundColor3 = "$Field"},
		Rules = {
			{
				Selector = "::UIListLayout",
				Properties = {FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder, ItemLineAlignment = Enum.ItemLineAlignment.Stretch},
			},
			-- Inside the editor: outside it, the card's clipping would cut the outline off.
			{
				Selector = "::UIStroke",
				Properties = {Color = "$Accent", Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, BorderStrokePosition = Enum.BorderStrokePosition.Inner},
				Transitions = {Transparency = "$Fast"},
			},
			{
				Selector = ">.CodeGutter",
				Properties = {
					FontFace = "$Editor",
					TextSize = 13,
					LineHeight = 1.2,
					TextColor3 = "$Placeholder",
					Size = UDim2.new(),
					AutomaticSize = Enum.AutomaticSize.XY,
					TextXAlignment = Enum.TextXAlignment.Right,
					TextYAlignment = Enum.TextYAlignment.Top,
				},
				Rules = {
					{Selector = "::UISizeConstraint", Properties = {MinSize = Vector2.new(40, MinHeight)}},
					{Selector = "::UIPadding", Properties = {PaddingRight = UDim.new(0, 10), PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8)}},
				},
			},
			{Selector = ">.CodeLine", Properties = {Size = UDim2.fromOffset(1, 0), BackgroundTransparency = 0, BackgroundColor3 = "$Border"}},
		},
	},
	{
		Selector = ".CodeEditor >.CodeArea",
		Priority = 2,
		Properties = {
			Size = UDim2.new(),
			AutomaticSize = Enum.AutomaticSize.Y,
			ScrollingDirection = Enum.ScrollingDirection.X,
			AutomaticCanvasSize = Enum.AutomaticSize.X,
			HorizontalScrollBarInset = Enum.ScrollBarInset.None,
		},
		Rules = {
			{Selector = "::UIFlexItem", Properties = {FlexMode = Enum.UIFlexMode.Fill}},
			{Selector = "::UISizeConstraint", Properties = {MinSize = Vector2.new(0, MinHeight)}},
			{
				Selector = ">.CodePainted",
				Properties = {
					FontFace = "$Editor",
					TextSize = FontSize,
					LineHeight = LineSpacing,
					RichText = true,
					AutomaticSize = Enum.AutomaticSize.XY,
					Size = UDim2.fromScale(1, 0),
					TextXAlignment = Enum.TextXAlignment.Left,
					TextYAlignment = Enum.TextYAlignment.Top,
					ZIndex = 2,
				},
				Rules = {{Selector = "::UIPadding", Properties = TextPadding}},
			},
			{
				Selector = ">.CodeInput",
				Properties = {
					FontFace = "$Editor",
					TextSize = FontSize,
					LineHeight = LineSpacing,
					AutomaticSize = Enum.AutomaticSize.XY,
					Size = UDim2.fromScale(1, 0),
					TextXAlignment = Enum.TextXAlignment.Left,
					TextYAlignment = Enum.TextYAlignment.Top,
					MultiLine = true,
					TextTransparency = 1,
					ZIndex = 3,
				},
				Rules = {{Selector = "::UIPadding", Properties = TextPadding}},
			},
			{
				Selector = ">.CodeMeasure",
				Properties = {FontFace = "$Editor", TextSize = FontSize, LineHeight = LineSpacing, Size = UDim2.new(), AutomaticSize = Enum.AutomaticSize.XY, Visible = false},
			},
			{Selector = ">.CodeCursor", Properties = {Size = UDim2.fromOffset(2, Pitch), BackgroundTransparency = 0, ZIndex = 4}},
			{Selector = ">.CodeCurrentLine", Properties = {Size = UDim2.new(1, 0, 0, Pitch), BackgroundTransparency = 0, ZIndex = 1}},
			{
				Selector = ">.CodeGuides",
				Properties = {Size = UDim2.fromScale(1, 1), ZIndex = 1},
				Rules = {{Selector = ">.CodeGuide", Properties = {BackgroundTransparency = 0, ZIndex = 1}}},
			},
		},
	},
	{Selector = ".CodeEditor.Focused", Priority = 2, Rules = {{Selector = "::UIStroke", Properties = {Transparency = 0}}}},
} :: {Style.Rule}

local function OpensBlock(Line: string): boolean
	for _, Pattern in BlockOpeners do
		if string.find(Line, Pattern) then
			return true
		end
	end

	return false
end

-- Each line's indentation level (a tab, or four spaces, to a level). A blank line takes the smaller level of the
-- lines around it, so guides run through blank lines inside a block.
local function IndentLevels(Source: string): {number}
	local Lines = string.split(Source, "\n")
	local Own: {number?} = {}
	local Before: {number} = {}
	local Levels: {number} = {}
	local Last = 0

	for Index, Line in Lines do
		if string.find(Line, "%S") then
			local Lead = string.match(Line, "^[ \t]*") :: string
			local Tabs = #(string.gsub(Lead, " ", ""))

			Own[Index] = Tabs + (#Lead - Tabs) // 4
			Last = Own[Index] :: number
		end

		Before[Index] = Last
	end

	local Next = 0

	for Index = #Lines, 1, -1 do
		local Level = Own[Index]

		if Level then
			Next = Level
			Levels[Index] = Level
		else
			Levels[Index] = math.min(Before[Index], Next)
		end
	end

	return Levels
end

local function Create(Options: Options): Frame
	local Gutter = Builder.Create(Instance.new("TextLabel"), "CodeGutter")
	local Painted = Builder.Create(Instance.new("TextLabel"), "CodePainted")
	local Input = Builder.Create(Instance.new("TextBox"), "CodeInput")
	local Measure = Builder.Create(Instance.new("TextLabel"), "CodeMeasure")
	local Caret = Builder.Create(Instance.new("Frame"), "CodeCursor")
	local CurrentLine = Builder.Create(Instance.new("Frame"), "CodeCurrentLine")
	local Guides = Builder.Create(Instance.new("Frame"), "CodeGuides")
	local Area = Builder.Create(Instance.new("ScrollingFrame"), "CodeArea", {CurrentLine, Guides, Painted, Input, Caret, Measure})
	local Root = Builder.Create(Instance.new("Frame"), "CodeEditor", {Gutter, Builder.Create(Instance.new("Frame"), "CodeLine"), Area})
	local Previous = Options.Value
	local DrawnGuides = ""
	local Blink: thread? = nil

	-- Width of Line as drawn in the editor's font.
	local function Width(Line: string): number
		Measure.Text = Line

		return Measure.TextBounds.X
	end

	-- One guide per run of lines indented past each level, at that level's tab stop.
	local function DrawGuides(Source: string, Color: Color3)
		local Levels = IndentLevels(Source)
		local Key = table.concat(Levels, ",")

		if Key ~= DrawnGuides then
			DrawnGuides = Key
			Guides:ClearAllChildren()

			for Depth = 1, math.max(0, table.unpack(Levels)) do
				local Left = PadLeft + Width(string.rep("\t", Depth - 1))
				local Start: number? = nil

				for Line = 1, #Levels + 1 do
					local Inside = (Levels[Line] or 0) >= Depth

					if Inside and not Start then
						Start = Line
					elseif not Inside then
						local First = Start

						if First then
							local Guide = Builder.Create(Instance.new("Frame"), "CodeGuide")

							Guide.Position = UDim2.fromOffset(Left, PadTop + (First - 1) * Pitch)
							Guide.Size = UDim2.fromOffset(1, (Line - First) * Pitch)
							Guide.Parent = Guides
							Start = nil
						end
					end
				end
			end
		end

		for _, Guide in Guides:GetChildren() do
			(Guide :: Frame).BackgroundColor3 = Color
		end
	end

	local function StopBlink()
		local Running = Blink

		if Running then
			Blink = nil
			task.cancel(Running)
		end
	end

	-- Shows the caret and restarts its blinking, as Studio does after every move.
	local function StartBlink()
		StopBlink()
		Caret.Visible = true
		Blink = task.spawn(function()
			while true do
				task.wait(BlinkSeconds)
				Caret.Visible = not Caret.Visible
			end
		end)
	end

	-- Puts the caret and the line highlight at the cursor, and scrolls sideways to keep the caret in view.
	local function PlaceCaret()
		local Cursor = Input.CursorPosition

		if Cursor < 1 or not Input:IsFocused() then
			StopBlink()
			Caret.Visible = false
			CurrentLine.Visible = false

			return
		end

		local Before = string.sub(Input.Text, 1, Cursor - 1)
		local Top = PadTop + (#string.split(Before, "\n") - 1) * Pitch
		local Left = PadLeft + Width(string.match(Before, "[^\n]*$") or "")
		local Scrolled = Area.CanvasPosition.X
		local Shown = Area.AbsoluteSize.X

		Caret.Position = UDim2.fromOffset(Left, Top)
		CurrentLine.Position = UDim2.fromOffset(0, Top)
		CurrentLine.Visible = true

		if Left < Scrolled + PadLeft then
			Area.CanvasPosition = Vector2.new(math.max(0, Left - PadLeft), 0)
		elseif Left > Scrolled + Shown - PadLeft then
			Area.CanvasPosition = Vector2.new(Left - Shown + PadLeft, 0)
		end

		StartBlink()
	end

	local function Paint()
		local Source = Input.Text
		local LineCount = #string.split(Source, "\n")
		local Numbers: {string} = {}
		local Colors = Syntax.Colors()

		for Line = 1, LineCount do
			Numbers[Line] = tostring(Line)
		end

		Gutter.Text = table.concat(Numbers, "\n")
		Root.BackgroundColor3 = Colors.Background
		Painted.TextColor3 = Colors.Text
		Caret.BackgroundColor3 = Colors.Text
		CurrentLine.BackgroundColor3 = Colors.CurrentLine
		Painted.Text = if Source == "" then `<font transparency="0.5">{Text.Escape(Options.Placeholder)}</font>` else Syntax.Highlight(Source)
		DrawGuides(Source, Colors.Whitespace)
	end

	-- After a line break is typed, repeats the previous line's indentation (one tab more after a block opener).
	-- Setting the text fires the text signal again; that pass sees more than one new character and leaves it alone.
	local function Indent()
		local Source = Input.Text
		local Cursor = Input.CursorPosition

		if #Source ~= #Previous + 1 or string.sub(Source, Cursor - 1, Cursor - 1) ~= "\n" then
			return
		end

		local Line = string.match(string.sub(Source, 1, Cursor - 2), "[^\n]*$") or ""
		local Indentation = `{string.match(Line, "^%s*")}{if OpensBlock(Line) then "\t" else ""}`

		if Indentation == "" then
			return
		end

		Input.Text = `{string.sub(Source, 1, Cursor - 1)}{Indentation}{string.sub(Source, Cursor)}`
		Input.CursorPosition = Cursor + #Indentation
	end

	Input.Text = Options.Value
	Caret.Visible = false
	CurrentLine.Visible = false
	Paint()

	Input:GetPropertyChangedSignal("Text"):Connect(function()
		Indent()
		Previous = Input.Text
		Paint()
		PlaceCaret()
		Options.OnChange(Input.Text)
	end)
	Input:GetPropertyChangedSignal("CursorPosition"):Connect(PlaceCaret)
	Input.Focused:Connect(function()
		Builder.SetTag(Root, "Focused", true)
		PlaceCaret()
	end)
	Input.FocusLost:Connect(function()
		Builder.SetTag(Root, "Focused", false)
		PlaceCaret()
	end)

	local StopWatching = Syntax.WatchColors(Paint)

	Root.Destroying:Connect(function()
		StopWatching()
		StopBlink()
	end)

	return Root
end

return {
	Create = Create,
	Rules = Rules,
}
