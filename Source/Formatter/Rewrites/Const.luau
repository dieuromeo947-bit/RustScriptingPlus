--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Turns `local` into `const` where the binding is never written: a `local` with values whose names are never
        written and that has enough values for Luau (as many values as names, or a last value that is a call or
        `...`), a `local function` whose name is never written, and an `if`, `elseif`, `while` or if-expression
        binding never written.
]]

local Resolve = require("./Scope")
local Tree = require("@Formatter/Syntax/Tree")
local Walk = require("./Walk")

type Token = Tree.Token

type State = {
	Resolution: Resolve.Resolution,
}

local function NeverWritten(State: State, Name: Token): boolean
	local Binding = State.Resolution.Bindings[Name]

	return Binding ~= nil and #Binding.Writes == 0
end

-- The `local` token as a `const` token, its trivia and position kept.
local function ConstToken(Local: Token): Token
	local Token = table.clone(Local)

	Token.Kind = "Identifier"
	Token.Text = "const"

	return Token
end

-- Luau's isEnoughValues: a `const` needs a value for every name.
local function HasEnoughValues(Names: number, Values: {Tree.Expression}): boolean
	local Last = Values[#Values]

	if Last and (Last.Kind == "Call" or (Last.Kind == "Literal" and Last.Token.Text == "...")) then
		return true
	end

	return #Values == Names
end

local function IsLocal(Keyword: Token): boolean
	return Keyword.Kind == "Symbol" and Keyword.Text == "local"
end

local function VisitLocal(State: State, Node: unknown): unknown
	local Declaration = Node :: Tree.Local

	if not IsLocal(Declaration.Keyword) or Declaration.Equal == nil then
		return Node
	elseif not HasEnoughValues(#Declaration.Names.Items, Declaration.Values.Items) then
		return Node
	end

	for _, Name in Declaration.Names.Items do
		if not NeverWritten(State, Name.Name) then
			return Node
		end
	end

	local Copy = table.clone(Declaration)

	Copy.Keyword = ConstToken(Declaration.Keyword)

	return Copy
end

local function VisitLocalFunction(State: State, Node: unknown): unknown
	local Function = Node :: Tree.LocalFunction

	if not IsLocal(Function.Keyword) or not NeverWritten(State, Function.Name) then
		return Node
	end

	local Copy = table.clone(Function)

	Copy.Keyword = ConstToken(Function.Keyword)

	return Copy
end

local function VisitBinding(State: State, Node: unknown): unknown
	local Binding = Node :: Tree.ConditionBinding

	if not IsLocal(Binding.Keyword) or not NeverWritten(State, Binding.Name) then
		return Node
	end

	local Copy = table.clone(Binding)

	Copy.Keyword = ConstToken(Binding.Keyword)

	return Copy
end

local function Const(Ast: Tree.Ast): Tree.Ast
	local Hooks = {
		Local = VisitLocal,
		LocalFunction = VisitLocalFunction,
		ConditionBinding = VisitBinding,
	} :: Walk.Hooks<State>

	return Walk(Ast, Hooks, {Resolution = Resolve(Ast)}) :: Tree.Ast
end

return Const
