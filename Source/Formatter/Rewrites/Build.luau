--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        What the rewrites share: reading a node (its only item, its comments, its source text) and building new
        nodes by parsing text, with the original's outer trivia moved onto the result.

    Invariants:
        - Text parsed here is Luau a rewrite built from parsed nodes; a parse error is a rewrite bug and is raised.
]]

local Parse = require("@Formatter/Syntax/Parser")
local Tree = require("@Formatter/Syntax/Tree")
local Trivia = require("@Formatter/Layout/Trivia")

type Token = Tree.Token

-- The list's one item, or nil when it has more or none.
local function Only<T>(List: Tree.List<T>): T?
	return if #List.Items == 1 then List.Items[1] else nil
end

local function HasComment(List: {Tree.Trivia}): boolean
	for _, Item in List do
		if Item.Kind == "Comment" or Item.Kind == "BlockComment" then
			return true
		end
	end

	return false
end

-- Whether Value has a comment; those before its first token count when Leading, those after its last token when
-- Trailing.
local function HasComments(Value: unknown, Leading: boolean, Trailing: boolean): boolean
	local First = Tree.FirstToken(Value)
	local Last = Tree.LastToken(Value)

	return Tree.Walk(Value, function(Token: Token): boolean?
		return ((Token ~= First or Leading) and HasComment(Token.Leading))
			or ((Token ~= Last or Trailing) and HasComment(Token.Trailing))
	end)
end

-- Whether Value has a `{` (a table or a table type) or a `function`: what would not read as one line inside an
-- idiom. Deciding on tokens rather than line breaks decides the same on the formatter's own output.
local function HasBlock(Value: unknown): boolean
	return Tree.Walk(Value, function(Token: Token): boolean?
		return Token.Kind == "Symbol" and (Token.Text == "{" or Token.Text == "function")
	end)
end

local function Width(List: {Tree.Trivia}): number
	local Total = 0

	for _, Item in List do
		Total += #Item.Text
	end

	return Total
end

-- The source text of Value without the trivia before its first token and after its last.
local function Text(Value: unknown): string
	local Source = Tree.Print(Value)
	local First = Tree.FirstToken(Value)
	local Last = Tree.LastToken(Value)

	if First == nil or Last == nil then
		return Source
	end

	return string.sub(Source, Width(First.Leading) + 1, #Source - Width(Last.Trailing))
end

-- Whether the statement at Index of Block can merge with the next one: a `;` after it, which the merge drops, holds
-- no comment.
local function CanMergeAfter(Block: Tree.Block, Index: number): boolean
	local Semicolon = Block.Semicolons[Index]

	return Semicolon == nil or not HasComments(Semicolon, true, true)
end

-- The first statement of Source.
local function Statement(Source: string): Tree.Statement
	return Parse(Source).Body.Statements[1]
end

-- The expression Source is.
local function Expression(Source: string): Tree.Expression
	local Last = Parse(`return {Source}`).Body.Last :: Tree.Return

	return Last.Values.Items[1]
end

-- New with the trivia before the first token of LeadingFrom and after the last token of TrailingFrom.
local function Transplant<T>(New: T, LeadingFrom: unknown, TrailingFrom: unknown): T
	local First = Tree.FirstToken(LeadingFrom)
	local Last = Tree.LastToken(TrailingFrom)

	return Trivia.WithTrailing(Trivia.WithLeading(New, if First then First.Leading else {}), if Last then Last.Trailing else {})
end

return {
	Only = Only,
	HasComments = HasComments,
	HasBlock = HasBlock,
	Text = Text,
	CanMergeAfter = CanMergeAfter,
	Statement = Statement,
	Expression = Expression,
	Transplant = Transplant,
}
