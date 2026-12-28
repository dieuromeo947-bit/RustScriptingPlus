--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Lays out a parsed file the way StyLua 2.6.0 does under the given options, returning the new tree.

    Design Notes:
        The rule modules fill in Rules as they are required, so they are all required here before any rule runs.
        Layout follows StyLua except where StyLua is wrong: it no longer crashes on `//` (StyLua lacks the operator
        in places), a `while local` binding is laid out like an `if` one, and the `;` after a `const` or compound
        assignment is kept where dropping it would join the next statement to it.
]]

local Rules = require("@self/Rules")
local SortRequires = require("@self/SortRequires")
local Style = require("@self/Style")
local Tokens = require("@self/Tokens")
local Tree = require("@Formatter/Syntax/Tree")

require("@self/Assignments")
require("@self/Blocks")
require("@self/Expressions")
require("@self/Functions")
require("@self/Statements")
require("@self/Tables")
require("@self/Types")

export type Options = Style.Options

local function Layout(Ast: Tree.Ast, Options: Options): Tree.Ast
	local Context = Style.New(Options)
	local Shape = Style.RootShape(Context)
	local Body = if Options.SortRequires then SortRequires(Context, Ast.Body) else Ast.Body

	return {Kind = "Ast", Body = Rules.Block(Context, Body, Shape), Eof = Tokens.FormatEof(Context, Ast.Eof, Shape)}
end

return Layout
