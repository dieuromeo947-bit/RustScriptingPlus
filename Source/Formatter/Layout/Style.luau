--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        The style the layout follows, whether formatting is switched off by `stylua: ignore start`, and the
        whitespace the layout inserts (new lines, indents, spaces), shaped by that style.

    Invariants:
        - A Context is never changed; Toggle returns a new one.

    Design Notes:
        `stylua: ignore` comments keep StyLua's spelling so code formatted by StyLua keeps its markers working.
]]

local Space = require("./Space")
local Tree = require("@Formatter/Syntax/Tree")

type Shape = Space.Shape
type Trivia = Tree.Trivia

export type Options = {
	ColumnWidth: number,
	IndentType: "Tabs" | "Spaces",
	IndentWidth: number,
	QuoteStyle: "AutoPreferDouble" | "AutoPreferSingle" | "ForceDouble" | "ForceSingle",
	CallParentheses: "Always" | "NoSingleString" | "NoSingleTable" | "None" | "Input",
	CollapseSimpleStatement: "Never" | "FunctionOnly" | "ConditionalOnly" | "Always" | "Input",
	SpaceAfterFunctionNames: "Never" | "Definitions" | "Calls" | "Always",
	-- `f( a )` and `t[ k ]`: a space inside a call's parentheses or an index's brackets that share a line with
	-- their contents.
	SpaceInsideCallParens: boolean,
	SpaceInsideIndexBrackets: boolean,
	PreserveBlockNewlineGaps: boolean,
	SortRequires: boolean,
}

export type Context = {
	Options: Options,
	-- Inside a `stylua: ignore start` region.
	Disabled: boolean,
	-- Widths already measured, by purpose and node (see Measure); shared by every context of one layout.
	Widths: {[string]: {[unknown]: {Width: number, OneLine: boolean}}},
}

local function New(Options: Options): Context
	return {Options = Options, Disabled = false, Widths = {}}
end

-- The trimmed lines of the comments in Trivia.
local function CommentLines(Trivia: {Trivia}): {string}
	local Lines: {string} = {}

	for _, Item in Trivia do
		local Body: string? = nil

		if Item.Kind == "Comment" then
			Body = string.sub(Item.Text, 3)
		elseif Item.Kind == "BlockComment" then
			Body = string.match(Item.Text, "^%-%-%[=*%[(.*)%]=*%]$")
		end

		if Body then
			for Line in string.gmatch(`{Body}\n`, "([^\n]*)\n") do
				table.insert(Lines, string.match(Line, "^%s*(.-)%s*$") :: string)
			end
		end
	end

	return Lines
end

local function LeadingOf(Node: unknown): {Trivia}
	local First = Tree.FirstToken(Node)

	return if First then First.Leading else {}
end

-- The context for Node and what follows it: `stylua: ignore start` and `stylua: ignore end` in its leading
-- comments switch formatting off and on.
local function Toggle(Context: Context, Node: unknown): Context
	local Disabled = Context.Disabled

	for _, Line in CommentLines(LeadingOf(Node)) do
		if Line == "stylua: ignore start" then
			Disabled = true
		elseif Line == "stylua: ignore end" then
			Disabled = false
		end
	end

	if Disabled == Context.Disabled then
		return Context
	end

	return {Options = Context.Options, Disabled = Disabled, Widths = Context.Widths}
end

-- Whether Node is formatted: not inside an ignored region, and not marked `stylua: ignore`.
local function ShouldFormat(Context: Context, Node: unknown): boolean
	if Context.Disabled then
		return false
	end

	for _, Line in CommentLines(LeadingOf(Node)) do
		if Line == "stylua: ignore" then
			return false
		end
	end

	return true
end

local function OmitStringParentheses(Context: Context): boolean
	local Mode = Context.Options.CallParentheses

	return Mode == "None" or Mode == "NoSingleString"
end

local function OmitTableParentheses(Context: Context): boolean
	local Mode = Context.Options.CallParentheses

	return Mode == "None" or Mode == "NoSingleTable"
end

-- Whether Node, as written in the source, sits on one line.
local function SpansSingleLine(Node: unknown): boolean
	local First = Tree.FirstToken(Node)
	local Last = Tree.LastToken(Node)

	return First ~= nil and Last ~= nil and First.Line == Last.EndLine
end

local function PreservesInput(Context: Context): boolean
	return Context.Options.CollapseSimpleStatement == "Input"
end

local function CollapseSimpleFunction(Context: Context, Node: unknown): boolean
	local Mode = Context.Options.CollapseSimpleStatement

	return Mode == "FunctionOnly" or Mode == "Always" or (PreservesInput(Context) and SpansSingleLine(Node))
end

local function CollapseEmptyFunction(Context: Context, Node: unknown): boolean
	return not PreservesInput(Context) or SpansSingleLine(Node)
end

local function CollapseSimpleConditional(Context: Context, Node: unknown): boolean
	local Mode = Context.Options.CollapseSimpleStatement

	return Mode == "ConditionalOnly" or Mode == "Always" or (PreservesInput(Context) and SpansSingleLine(Node))
end

local function PreserveBlockNewlineGaps(Context: Context): boolean
	return Context.Options.PreserveBlockNewlineGaps
end

-- Whitespace

local function Whitespace(Text: string): Trivia
	return {Kind = "Whitespace", Text = Text, Start = 0, End = 0}
end

local NewLineTrivia = Whitespace("\n")

local function NewLine(): Trivia
	return NewLineTrivia
end

local function Spaces(Count: number): Trivia
	return Whitespace(string.rep(" ", Count))
end

-- The indent for Level indent levels.
local function PlainIndent(Context: Context, Level: number): Trivia
	if Context.Options.IndentType == "Tabs" then
		return Whitespace(string.rep("\t", Level))
	end

	return Whitespace(string.rep(" ", Level * Context.Options.IndentWidth))
end

-- The indent at the start of a line laid out in Shape.
local function Indent(Context: Context, Shape: Shape): Trivia
	return PlainIndent(Context, Shape.Block + Shape.Additional)
end

-- The space between a function's name and its parameters in a definition.
local function DefinitionSpace(Context: Context): Trivia
	local Mode = Context.Options.SpaceAfterFunctionNames

	return Spaces(if Mode == "Always" or Mode == "Definitions" then 1 else 0)
end

-- The space between a called expression and its arguments.
local function CallSpace(Context: Context): Trivia
	local Mode = Context.Options.SpaceAfterFunctionNames

	return Spaces(if Mode == "Always" or Mode == "Calls" then 1 else 0)
end

-- The spaces inside each of a call's parentheses when its arguments share their line.
local function CallPadding(Context: Context): number
	return if Context.Options.SpaceInsideCallParens then 1 else 0
end

-- The spaces inside each of an index's brackets when its key shares their line.
local function IndexPadding(Context: Context): number
	return if Context.Options.SpaceInsideIndexBrackets then 1 else 0
end

-- The root shape for Context's style.
local function RootShape(Context: Context): Shape
	return Space.New(Context.Options.IndentWidth, Context.Options.ColumnWidth)
end

return {
	New = New,
	Toggle = Toggle,
	ShouldFormat = ShouldFormat,
	OmitStringParentheses = OmitStringParentheses,
	OmitTableParentheses = OmitTableParentheses,
	SpansSingleLine = SpansSingleLine,
	CollapseSimpleFunction = CollapseSimpleFunction,
	CollapseEmptyFunction = CollapseEmptyFunction,
	CollapseSimpleConditional = CollapseSimpleConditional,
	PreserveBlockNewlineGaps = PreserveBlockNewlineGaps,
	Whitespace = Whitespace,
	NewLine = NewLine,
	Spaces = Spaces,
	PlainIndent = PlainIndent,
	Indent = Indent,
	DefinitionSpace = DefinitionSpace,
	CallSpace = CallSpace,
	CallPadding = CallPadding,
	IndexPadding = IndexPadding,
	RootShape = RootShape,
}
