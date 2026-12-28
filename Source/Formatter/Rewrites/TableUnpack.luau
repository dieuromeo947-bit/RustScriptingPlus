--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Turns reads of the global `unpack` (Lua 5.1's name) into `table.unpack`: `unpack(t)` and the value `unpack`.
        In Luau both names hold the same function.

    Invariants:
        - Only reads change, never `unpack = ...`, `function unpack()` or `unpack.x`; the file is left alone when it
          declares a local named `unpack` or `table`, so both names are the globals.

    Design Notes:
        Our tree uses one Name node for a read, an assignment target and the prefix of a call or index, so the
        hooks for those parents mark the names a plain read must not turn into (State.Kept) before the walk reaches
        them.
]]

local Resolve = require("./Scope")
local Tokens = require("@Formatter/Layout/Tokens")
local Tree = require("@Formatter/Syntax/Tree")
local Walk = require("./Walk")

type Token = Tree.Token

type State = {
	Resolution: Resolve.Resolution,
	-- Name nodes left as they are: assignment targets and prefixes.
	Kept: {[Tree.Name]: boolean},
}

local function IsGlobalUnpack(State: State, Node: Tree.Expression): boolean
	return Node.Kind == "Name" and Node.Token.Text == "unpack" and State.Resolution.Uses[Node.Token] == nil
end

-- `table` with the trivia before `unpack`, and the `.unpack` index after it with the trivia after.
local function TableUnpack(Token: Token): (Tree.Name, Tree.DotIndex)
	local Table = Tokens.New("Identifier", "table", Token.Leading, {})
	local Name = Tokens.New("Identifier", "unpack", {}, Token.Trailing)

	return {Kind = "Name", Token = Table}, {Kind = "DotIndex", Dot = Tokens.Symbol("."), Name = Name}
end

local function VisitCall(State: State, Node: unknown): unknown
	local Call = Node :: Tree.Call
	local Prefix = Call.Prefix

	if Prefix.Kind ~= "Name" then
		return Node
	elseif not IsGlobalUnpack(State, Prefix) or Call.Suffixes[1].Kind ~= "AnonymousCall" then
		State.Kept[Prefix] = true

		return Node
	end

	local Table, Index = TableUnpack(Prefix.Token)
	local Suffixes = table.clone(Call.Suffixes)
	local Copy = table.clone(Call)

	table.insert(Suffixes, 1, Index)
	Copy.Prefix = Table
	Copy.Suffixes = Suffixes

	return Copy
end

local function VisitIndex(State: State, Node: unknown): unknown
	local Prefix = (Node :: Tree.Index).Prefix

	if Prefix.Kind == "Name" then
		State.Kept[Prefix] = true
	end

	return Node
end

local function KeepTargets(State: State, Targets: {Tree.Expression})
	for _, Target in Targets do
		if Target.Kind == "Name" then
			State.Kept[Target] = true
		end
	end
end

local function VisitAssignment(State: State, Node: unknown): unknown
	KeepTargets(State, (Node :: Tree.Assignment).Targets.Items)

	return Node
end

local function VisitCompoundAssignment(State: State, Node: unknown): unknown
	KeepTargets(State, {(Node :: Tree.CompoundAssignment).Target})

	return Node
end

local function VisitName(State: State, Node: unknown): unknown
	local Name = Node :: Tree.Name

	if State.Kept[Name] or not IsGlobalUnpack(State, Name) then
		return Node
	end

	local Table, Index = TableUnpack(Name.Token)

	return {Kind = "Index", Prefix = Table, Suffixes = {Index}} :: Tree.Index
end

local function TableUnpackRewrite(Ast: Tree.Ast): Tree.Ast
	local Resolution = Resolve(Ast)

	for _, Binding in Resolution.Bindings do
		if Binding.Name == "unpack" or Binding.Name == "table" then
			return Ast
		end
	end

	local Hooks = {
		Call = VisitCall,
		Index = VisitIndex,
		Assignment = VisitAssignment,
		CompoundAssignment = VisitCompoundAssignment,
		Name = VisitName,
	} :: Walk.Hooks<State>

	return Walk(Ast, Hooks, {Resolution = Resolution, Kept = {}} :: State) :: Tree.Ast
end

return TableUnpackRewrite
