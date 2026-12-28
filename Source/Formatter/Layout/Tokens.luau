--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Formats single tokens with their trivia: normalizes number and string text and quotes, keeps comments
        (re-indented, one blank line at most between them), and drops the source's whitespace, which the layout
        replaces with its own.

    Invariants:
        - A formatted or made token has positions 0, as a token StyLua creates has.

    Design Notes:
        Mirrors StyLua's general formatter: Format keeps a token's text, Symbol swaps it for wanted text (`,` for
        `;`, `then`, ...), End also drops blank lines before the token, Eof keeps only comments at the file end.
]]

local Style = require("./Style")
local Space = require("./Space")
local Tree = require("@Formatter/Syntax/Tree")

type Context = Style.Context
type Shape = Space.Shape
type Token = Tree.Token
type Trivia = Tree.Trivia
type TokenKind = Tree.TokenKind

export type Position = "Leading" | "Trailing"

-- A token made by the formatter.
local function New(Kind: TokenKind, Text: string, Leading: {Trivia}?, Trailing: {Trivia}?): Token
	return {
		Kind = Kind,
		Text = Text,
		Leading = Leading or {},
		Trailing = Trailing or {},
		Start = 0,
		End = 0,
		Line = 0,
		EndLine = 0,
	}
end

local function Symbol(Text: string, Leading: {Trivia}?, Trailing: {Trivia}?): Token
	return New("Symbol", Text, Leading, Trailing)
end

-- Strings

-- The quote a string with Literal as its content gets under the style.
local function QuoteFor(Context: Context, Literal: string): string
	local Style = Context.Options.QuoteStyle

	if Style == "ForceDouble" then
		return "\""
	elseif Style == "ForceSingle" then
		return "'"
	end

	local Preferred = if Style == "AutoPreferDouble" then "\"" else "'"
	local Singles = #string.gsub(Literal, "[^']", "")
	local Doubles = #string.gsub(Literal, "[^\"]", "")

	if Singles == Doubles then
		return Preferred
	end

	return if Singles > Doubles then "\"" else "'"
end

-- Escapes StyLua removes: a backslash before a character with no escape meaning.
local function IsUnnecessaryEscape(Character: string): boolean
	return not string.find(Character, "^[\n\r\"'0-9\\abfnrtuvxz]$")
end

-- A quoted string with the style's quotes, escaping only the quotes that need it.
local function FormatQuotedString(Context: Context, Text: string): string
	local Literal = string.sub(Text, 2, -2)
	local Quote = QuoteFor(Context, Literal)
	local Parts = {Quote}
	local Index = 1
	local Length = #Literal

	while Index <= Length do
		local Character = string.sub(Literal, Index, Index)

		if Character == "\\" and Index < Length then
			local Escaped = string.match(Literal, utf8.charpattern, Index + 1) or string.sub(Literal, Index + 1, Index + 1)

			if Escaped == "'" or Escaped == "\"" then
				table.insert(Parts, if Escaped == Quote then `\\{Escaped}` else Escaped)
			elseif IsUnnecessaryEscape(Escaped) then
				table.insert(Parts, Escaped)
			else
				table.insert(Parts, `\\{Escaped}`)
			end

			Index += 1 + #Escaped
		elseif Character == "'" or Character == "\"" then
			table.insert(Parts, if Character == Quote then `\\{Character}` else Character)
			Index += 1
		else
			local Next = string.find(Literal, "[\\'\"]", Index)
			local Stop = if Next then Next - 1 else Length

			table.insert(Parts, string.sub(Literal, Index, Stop))
			Index = Stop + 1
		end
	end

	table.insert(Parts, Quote)

	return table.concat(Parts)
end

-- The formatted text of a token.
local function FormatText(Context: Context, Token: Token): string
	local Text = Token.Text

	if Token.Kind == "Number" then
		return if string.byte(Text, 1) == 46 then `0{Text}` else Text
	elseif Token.Kind == "String" then
		if string.byte(Text, 1) == 91 then
			return (string.gsub(Text, "\r\n", "\n"))
		end

		return FormatQuotedString(Context, Text)
	end

	return Text
end

-- Trivia

local function TrimEnd(Text: string): string
	return (string.gsub(Text, "%s+$", ""))
end

-- One piece of trivia formatted at Position: the trivia to put before it, itself, and the trivia after it.
local function FormatTrivia(Context: Context, Item: Trivia, Position: Position, Shape: Shape): ({Trivia}?, Trivia, {Trivia}?)
	if Item.Kind == "Shebang" then
		return nil, {Kind = "Shebang", Text = TrimEnd(Item.Text), Start = 0, End = 0}, {Style.NewLine()}
	elseif Item.Kind == "Comment" then
		local Comment = {Kind = "Comment", Text = TrimEnd(Item.Text), Start = 0, End = 0} :: Trivia

		if Position == "Leading" then
			return {Style.Indent(Context, Shape)}, Comment, {Style.NewLine()}
		end

		return {Style.Spaces(1)}, Comment, nil
	elseif Item.Kind == "BlockComment" then
		local Comment = {Kind = "BlockComment", Text = (string.gsub(Item.Text, "\r\n", "\n")), Start = 0, End = 0} :: Trivia

		if Position == "Leading" then
			return {Style.Indent(Context, Shape)}, Comment, {Style.NewLine()}
		end

		return nil, Comment, nil
	end

	return nil, Item, nil
end

local function Append(Target: {Trivia}, Items: {Trivia}?)
	if Items then
		table.move(Items, 1, #Items, #Target + 1, Target)
	end
end

local function HasNewLine(Item: Trivia?): boolean
	return Item ~= nil and Item.Kind == "Whitespace" and string.find(Item.Text, "\n", 1, true) ~= nil
end

local function IsAnyComment(Item: Trivia?): boolean
	return Item ~= nil and (Item.Kind == "Comment" or Item.Kind == "BlockComment")
end

-- Whether Next starts where Item ends in the source. Layout-made trivia have no position, and layouts collect
-- comments without the whitespace between them, so only source positions tell that two comments touch.
local function Follows(Item: Trivia, Next: Trivia): boolean
	return Item.End > 0 and Next.Start == Item.End
end

-- The index of the comment written on the same line right after Block (at Index - 1), with whether spaces
-- separate them; nil when none is.
local function FindAttachedComment(List: {Trivia}, Block: Trivia, Index: number): (number?, boolean)
	local Item = List[Index]
	local After = List[Index + 1]

	if Item == nil or not Follows(Block, Item) then
		return nil, false
	elseif IsAnyComment(Item) then
		return Index, false
	elseif Item.Kind == "Whitespace" and not HasNewLine(Item) and IsAnyComment(After) and Follows(Item, After) then
		return Index + 1, true
	end

	return nil, false
end

-- The trivia of a token, formatted at Position: source whitespace is dropped; leading comments go on their own
-- indented lines, with at most one blank line kept before each; trailing comments follow a space.
-- A comment written on the same line right after a block comment stays on that line (`--[[ Title ]]--`), touching
-- it or one space after it as written; StyLua puts it on a line of its own.
local function LoadTrivia(Context: Context, List: {Trivia}, Position: Position, Shape: Shape): {Trivia}
	local Result: {Trivia} = {}
	local NewLines = 0
	local Index = 1
	-- Whether the comment at Index continues the line of the block comment before it, and touches it.
	local Attached = false
	local Touching = false

	while Index <= #List do
		local Item = List[Index]
		local Next = List[Index + 1]

		Index += 1

		if Item.Kind == "Whitespace" then
			if Position == "Leading" and HasNewLine(Item) then
				NewLines += 1

				if NewLines == 1 then
					table.insert(Result, Style.NewLine())
				end
			elseif Position == "Trailing" and Next and Next.Kind == "BlockComment" and not HasNewLine(Item) then
				table.insert(Result, Style.Spaces(1))
			end

			continue
		end

		if Position == "Leading" and HasNewLine(Next) then
			Index += 1
		end

		NewLines = 0

		local Before, Formatted, After = FormatTrivia(Context, Item, Position, Shape)

		if not Attached then
			Append(Result, Before)
		elseif not Touching then
			table.insert(Result, Style.Spaces(1))
		end

		table.insert(Result, Formatted)

		local AttachedIndex: number? = nil
		local Spaced = false

		if Item.Kind == "BlockComment" then
			AttachedIndex, Spaced = FindAttachedComment(List, Item, Index)
		end

		Attached = AttachedIndex ~= nil
		Touching = Attached and not Spaced

		if AttachedIndex then
			Index = AttachedIndex
		else
			Append(Result, After)
		end
	end

	return Result
end

local function Positionless(Token: Token, Text: string, Leading: {Trivia}, Trailing: {Trivia}): Token
	return New(Token.Kind, Text, Leading, Trailing)
end

-- Token with its text and trivia formatted.
local function Format(Context: Context, Token: Token, Shape: Shape): Token
	return Positionless(
		Token,
		FormatText(Context, Token),
		LoadTrivia(Context, Token.Leading, "Leading", Shape),
		LoadTrivia(Context, Token.Trailing, "Trailing", Shape)
	)
end

-- Token with a space made before its text (after its leading trivia) and after it (before its trailing trivia).
local function Spaced(Token: Token, Before: boolean, After: boolean): Token
	local Copy = table.clone(Token)

	if Before then
		Copy.Leading = table.clone(Token.Leading)
		table.insert(Copy.Leading, Style.Spaces(1))
	end

	if After then
		Copy.Trailing = table.clone(Token.Trailing)
		table.insert(Copy.Trailing, 1, Style.Spaces(1))
	end

	return Copy
end

-- Token replaced by the symbol Text, keeping its formatted trivia. Spaces at the edges of Text (StyLua's wanted
-- symbols such as " = " or "if ") become trivia between the symbol and its own trivia, so the token's text is
-- always the bare symbol.
local function FormatSymbol(Context: Context, Token: Token, Text: string, Shape: Shape): Token
	local Bare = string.match(Text, "^ *(.-) *$") :: string
	local Formatted = Symbol(
		Bare,
		LoadTrivia(Context, Token.Leading, "Leading", Shape),
		LoadTrivia(Context, Token.Trailing, "Trailing", Shape)
	)

	return Spaced(Formatted, string.byte(Text, 1) == 32, string.byte(Text, -1) == 32)
end

-- A token closing a block or bracket (`end`, `}`, `)`): its leading comments indented one level deeper when
-- IndentComments, and the blank lines before it dropped unless the style keeps them.
local function FormatEnd(Context: Context, Token: Token, IndentComments: boolean, Shape: Shape): Token
	local Leading = LoadTrivia(
		Context,
		Token.Leading,
		"Leading",
		if IndentComments then Space.IncrementAdditionalIndent(Shape) else Shape
	)
	local Trailing = LoadTrivia(Context, Token.Trailing, "Trailing", Shape)

	if not Style.PreserveBlockNewlineGaps(Context) then
		local Kept: {Trivia} = {}
		local Stopped = false

		for Index = #Leading, 1, -1 do
			local Item = Leading[Index]

			if Item.Kind == "Whitespace" then
				local Previous = Leading[Index - 1]
				local AfterComment = Previous ~= nil and (Previous.Kind == "Comment" or Previous.Kind == "BlockComment")

				if Stopped or not HasNewLine(Item) or AfterComment then
					table.insert(Kept, 1, Item)
				end
			else
				table.insert(Kept, 1, Item)
				Stopped = true
			end
		end

		Leading = Kept
	end

	return Positionless(Token, Token.Text, Leading, Trailing)
end

-- The end of the file: kept as is when not formatted; otherwise only its comments stay, ending with a new line.
local function FormatEof(Context: Context, Token: Token, Shape: Shape): Token
	if not Style.ShouldFormat(Context, Token) then
		return Token
	end

	local Leading = LoadTrivia(Context, Token.Leading, "Leading", Shape)

	while #Leading > 0 and Leading[#Leading].Kind == "Whitespace" do
		table.remove(Leading)
	end

	if #Leading > 0 then
		table.insert(Leading, Style.NewLine())
	end

	return New("Eof", "", Leading, {})
end

return {
	New = New,
	Symbol = Symbol,
	FormatText = FormatText,
	LoadTrivia = LoadTrivia,
	Format = Format,
	Spaced = Spaced,
	FormatSymbol = FormatSymbol,
	FormatEnd = FormatEnd,
	FormatEof = FormatEof,
}
