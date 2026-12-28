--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Lays out comma-separated lists: on one line (`a, b, c`), hanging one item per line, or one item per line
        inside brackets.

    Design Notes:
        A list laid out inside brackets ends every item with a separator token; when the source item had no comma
        the separator is a formatter-made token whose text is the new line (StyLua does the same), so the list
        prints right without a separate place for that line break.
]]

local Style = require("./Style")
local Space = require("./Space")
local Tokens = require("./Tokens")
local Tree = require("@Formatter/Syntax/Tree")
local Trivia = require("./Trivia")

type Context = Style.Context
type Shape = Space.Shape
type Token = Tree.Token
type List<T> = Tree.List<T>

export type Formatter<T> = (Context, T, Shape) -> T

local function NewList<T>(): List<T>
	return {Kind = "List", Items = {}, Separators = {}}
end

-- Items on one line: `a, b, c`.
local function Format<T>(Context: Context, Source: List<T>, Start: Shape, Item: Formatter<T>): List<T>
	local Result = NewList<<T>>()
	local Current = Start

	for Position, Value in Source.Items do
		local Formatted = Item(Context, Value, Current)
		local Separator = Source.Separators[Position]

		table.insert(Result.Items, Formatted)

		if Separator then
			table.insert(
				Result.Separators,
				Trivia.AppendTrailing(Tokens.FormatSymbol(Context, Separator, ",", Current), {Style.Spaces(1)})
			)
			Current = Space.Add(Space.TakeLastLine(Current, Formatted), 2)
		end
	end

	return Result
end

-- Items after the first each on a new line, hung HangLevel levels deeper when given; comments after an item move
-- after its comma.
local function FormatMultiline<T>(
	Context: Context,
	Source: List<T>,
	Start: Shape,
	Item: Formatter<T>,
	HangLevel: number?
): List<T>
	local Result = NewList<<T>>()
	local Hanging = if HangLevel then Space.AddIndentLevel(Start, HangLevel) else Start

	for Position, Value in Source.Items do
		local Current = if Position == 1 then Start else Space.Reset(Hanging)
		local Formatted = Item(Context, Value, Current)

		if Position > 1 then
			Formatted = Trivia.PrependNewLineIndent(Context, Formatted, Hanging)
		end

		local Separator = Source.Separators[Position]

		if Separator then
			local Comments = Trivia.TrailingComments(Formatted)
			local Comma = Tokens.FormatSymbol(Context, Separator, ",", Current)

			table.move(Comma.Trailing, 1, #Comma.Trailing, #Comments + 1, Comments)
			Formatted = Trivia.WithTrailing(Formatted, {})
			table.insert(Result.Separators, Trivia.WithTrailing(Comma, Comments))
		end

		table.insert(Result.Items, Formatted)
	end

	return Result
end

-- Items one line, unless comments inside the list force one item per line.
local function TryFormat<T>(
	Context: Context,
	Source: List<T>,
	Start: Shape,
	Item: Formatter<T>,
	HangLevel: number?
): List<T>
	if Trivia.ListHasInlineComments(Source :: List<unknown>, false) then
		return FormatMultiline(Context, Source, Start, Item, HangLevel)
	end

	return Format(Context, Source, Start, Item)
end

-- Items each on its own line between Open and Close, one level deeper than Start.
local function FormatContainedMultiline<T>(
	Context: Context,
	Open: Token,
	Source: List<T>,
	Close: Token,
	Item: Formatter<T>,
	Start: Shape
): (Token, List<T>, Token)
	local FormattedOpen = Trivia.AppendTrailing(Tokens.Format(Context, Open, Start), {Style.NewLine()})
	local FormattedClose =
		Trivia.AppendLeading(Tokens.FormatEnd(Context, Close, true, Start), {Style.Indent(Context, Start)})
	local Result = NewList<<T>>()
	local Inner = Space.Reset(Space.IncrementAdditionalIndent(Start))

	for Position, Value in Source.Items do
		local Formatted = Trivia.AppendLeading(Item(Context, Value, Inner), {Style.Indent(Context, Inner)})
		local Multiline = Trivia.TrailingComments(Formatted, "Multiline")
		local SingleLine = Trivia.TrailingComments(Formatted, "Single")

		Formatted = Trivia.WithTrailing(Formatted, Multiline)

		local Separator = Source.Separators[Position]

		if Separator then
			local Comma = Tokens.FormatSymbol(Context, Separator, ",", Inner)
			local Trailing = table.clone(Comma.Trailing)

			for _, Comment in Trivia.Comments(Comma.Leading) do
				table.insert(Trailing, Style.NewLine())
				table.insert(Trailing, Style.Indent(Context, Inner))
				table.insert(Trailing, Comment)
			end

			table.move(SingleLine, 1, #SingleLine, #Trailing + 1, Trailing)
			table.insert(Trailing, Style.NewLine())
			table.insert(Result.Separators, Tokens.Symbol(",", {}, Trailing))
		else
			table.insert(Result.Separators, Tokens.New("Whitespace", "\n", SingleLine, {}))
		end

		table.insert(Result.Items, Formatted)
	end

	return FormattedOpen, Result, FormattedClose
end

return {
	New = NewList,
	Format = Format,
	FormatMultiline = FormatMultiline,
	TryFormat = TryFormat,
	FormatContainedMultiline = FormatContainedMultiline,
}
