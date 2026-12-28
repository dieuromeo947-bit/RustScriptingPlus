--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Lays out statements: `do`, `for`, `if`, `repeat` and `while` blocks and call statements here, the rest
        through their rules, each on its own indented line; and a statement without that trivia, for an `if` guard
        collapsed onto one line.

    Design Notes:
        Remakes StyLua's stmt.rs. A condition hangs below its keyword when it is too wide or holds comments; a
        `local`/`const` binding stays on the keyword line while the condition hangs. A `while` binding is laid out
        like an `if` one (StyLua leaves it as written).
]]

local Lists = require("./Lists")
local Rules = require("./Rules")
local Shapes = require("./Shapes")
local Space = require("./Space")
local Style = require("./Style")
local Tokens = require("./Tokens")
local Tree = require("@Formatter/Syntax/Tree")
local Trivia = require("./Trivia")

type Context = Style.Context
type Shape = Space.Shape
type Token = Tree.Token
type Expression = Tree.Expression
type List<T> = Tree.List<T>

-- The condition of an `if`, `elseif` or `while` laid out on the keyword line or hung below it.
type Header = {
	Keyword: Token,
	Binding: Tree.ConditionBinding?,
	Condition: Expression,
	Close: Token,
}

local function RemoveConditionParentheses(Node: Expression): Expression
	if Node.Kind ~= "Parentheses" then
		return Node
	end

	local Comments = Trivia.TrailingComments(Node)

	return Trivia.AppendTrailing(Node.Inner, Comments)
end

local function FormatDo(Context: Context, Node: Tree.Do, Shape: Shape): Tree.Do
	local Leading = {Style.Indent(Context, Shape)}
	local Trailing = {Style.NewLine()}
	local Do = Tokens.FormatSymbol(Context, Node.Do, "do", Shape)
	local End = Tokens.FormatEnd(Context, Node.End, true, Shape)

	return {
		Kind = "Do",
		Do = Trivia.AppendTrailing(Trivia.AppendLeading(Do, Leading), Trailing),
		Body = Rules.Block(Context, Node.Body, Space.IncrementBlockIndent(Space.Reset(Shape))),
		End = Trivia.AppendTrailing(Trivia.AppendLeading(End, Leading), Trailing),
	}
end

-- Whether a generic for stays on one line around its single value: a call with one table as its argument, and no
-- comments around it.
local function HugsGenericFor(Values: List<Expression>): boolean
	if #Values.Items ~= 1 then
		return false
	end

	local Value = Values.Items[1]

	if Trivia.HasLeadingComments(Value, "All") or Trivia.HasTrailingComments(Value, "All") then
		return false
	elseif Value.Kind ~= "Call" or #Value.Suffixes ~= 1 then
		return false
	end

	local Suffix = Value.Suffixes[1]

	if Suffix.Kind ~= "AnonymousCall" then
		return false
	elseif Suffix.Args.Kind == "Table" then
		return true
	elseif Suffix.Args.Kind == "ArgumentList" then
		local Arguments = Suffix.Args.Arguments.Items

		return #Arguments == 1 and Arguments[1].Kind == "Table"
	end

	return false
end

local function FormatGenericFor(Context: Context, Node: Tree.GenericFor, Shape: Shape): Tree.GenericFor
	local Leading = {Style.Indent(Context, Shape)}
	local NamesShape = Space.Add(Shape, 4)

	-- StyLua keeps the loop names and their types apart, so the names are measured without the types.
	local Names = {Kind = "List", Items = {}, Separators = Node.Names.Separators} :: List<Token>
	local Types: {[number]: Tree.TypeSpecifier} = {}
	local TypesWidth = 0

	for Index, Parameter in Node.Names.Items do
		Names.Items[Index] = Parameter.Name

		if Parameter.Type then
			local Type = Rules.TypeSpecifier(Context, Parameter.Type, NamesShape)

			Types[Index] = Type
			TypesWidth += #Tree.Print(Type)
		end
	end

	local SingleLineNames = Lists.Format(Context, Names, NamesShape, Tokens.Format)
	local SingleLineShape = Space.Add(Space.TakeFirstLine(NamesShape, SingleLineNames), TypesWidth)
	local NamesMultiline = Trivia.ContainsComments(Names)
		or Trivia.SpansMultipleLines(SingleLineNames)
		or Space.OverBudget(SingleLineShape)

	local FormattedNames = SingleLineNames

	if NamesMultiline then
		local MultilineShape = Space.IncrementAdditionalIndent(Space.Reset(NamesShape))

		FormattedNames = Trivia.AppendLeading(
			Lists.FormatMultiline(Context, Names, MultilineShape, Tokens.Format, nil),
			{Style.NewLine(), Style.Indent(Context, MultilineShape)}
		)
	end

	local Parameters = {Kind = "List", Items = {}, Separators = FormattedNames.Separators} :: List<Tree.Parameter>

	for Index, Name in FormattedNames.Items do
		Parameters.Items[Index] = {Kind = "Parameter", Name = Name, Type = Types[Index]}
	end

	local InShape = if NamesMultiline then Space.Add(Space.Reset(NamesShape), 3) else Space.Add(SingleLineShape, 4)
	local SingleLineValues = Lists.Format(Context, Node.Values, InShape, Rules.Expression)
	local ValuesMultiline = (
		Trivia.HasTrailingComments(Node.In, "All")
		or Trivia.ContainsComments(Node.Values)
		or Trivia.SpansMultipleLines(SingleLineValues)
		or Space.OverBudget(Space.TakeFirstLine(InShape, SingleLineValues))
	) and not HugsGenericFor(Node.Values)

	local NewLineIndent = {Style.NewLine(), Style.Indent(Context, InShape)}
	local In: Token

	if NamesMultiline then
		In = Trivia.AppendLeading(Tokens.FormatSymbol(Context, Node.In, if ValuesMultiline then "in" else "in ", InShape), NewLineIndent)
	else
		In = Tokens.FormatSymbol(Context, Node.In, if ValuesMultiline then " in" else " in ", InShape)
	end

	local Values = SingleLineValues
	local Do: Token

	if ValuesMultiline then
		local MultilineShape = Space.IncrementAdditionalIndent(Space.Reset(InShape))

		Values = Trivia.PrependNewLineIndent(
			Context,
			Lists.FormatMultiline(Context, Node.Values, MultilineShape, Rules.Expression, nil),
			MultilineShape
		)
		Do = Trivia.AppendLeading(Tokens.FormatSymbol(Context, Node.Do, "do", InShape), NewLineIndent)
	else
		Do = Tokens.FormatSymbol(Context, Node.Do, " do", InShape)
	end

	local For = Tokens.FormatSymbol(Context, Node.For, if NamesMultiline then "for" else "for ", NamesShape)
	local End = Tokens.FormatEnd(Context, Node.End, true, InShape)

	return {
		Kind = "GenericFor",
		For = Trivia.AppendLeading(For, Leading),
		Names = Parameters,
		In = In,
		Values = Values,
		Do = Trivia.AppendTrailing(Do, {Style.NewLine()}),
		Body = Rules.Block(Context, Node.Body, Space.IncrementBlockIndent(Space.Reset(InShape))),
		End = Trivia.AppendTrailing(Trivia.AppendLeading(End, Leading), {Style.NewLine()}),
	}
end

-- Whether comments before an `elseif` or `else` were written deeper than Shape's indent, so they stay one level
-- deeper, with the block they follow.
local function ShouldIndentFurther(Leading: {Tree.Trivia}, Shape: Shape): boolean
	local Level = Shape.Block + Shape.Additional

	for Index, Item in Leading do
		local Next = Leading[Index + 1]

		if not Next or Item.Kind ~= "Whitespace" or not Trivia.IsComment(Next) then
			continue
		end

		local Tabs = 0
		local Spaces = 0

		for Position = #Item.Text, 1, -1 do
			local Byte = string.byte(Item.Text, Position)

			if Byte == 10 or Byte == 13 then
				break
			elseif Byte == 9 then
				Tabs += 1
			elseif Byte == 32 then
				Spaces += 1
			end
		end

		if (if Tabs > 0 then Tabs else Spaces // Shape.IndentWidth) > Level then
			return true
		end
	end

	return false
end

-- A multiline binding: a new line after `=` when the condition hangs below it, and the binding moved onto its own
-- line when the keyword before it has comments.
local function HangBinding(
	Context: Context,
	Binding: Tree.ConditionBinding,
	Shape: Shape,
	HangCondition: boolean,
	KeywordHasComments: boolean
): Tree.ConditionBinding
	local Equal = Binding.Equal

	if HangCondition then
		Equal = if Trivia.HasTrailingComments(Equal, "All")
			then Trivia.AppendTrailing(Equal, {Style.NewLine()})
			else Trivia.WithTrailing(Equal, {Style.NewLine()})
	end

	local Keyword = if KeywordHasComments
		then Trivia.AppendLeading(
			Binding.Keyword,
			{Style.Indent(Context, Space.IncrementAdditionalIndent(Space.Reset(Shape)))}
		)
		else Binding.Keyword

	return {Kind = "ConditionBinding", Keyword = Keyword, Name = Binding.Name, Type = Binding.Type, Equal = Equal}
end

-- The keyword, binding, condition and closing `then`/`do` of an `if`, `elseif` or `while` laid out multiline: the
-- condition hangs below the keyword, or below the binding, which stays on the keyword line.
local function FormatMultilineCondition(
	Context: Context,
	Keyword: Token,
	Binding: Tree.ConditionBinding?,
	Condition: Expression,
	SingleLineCondition: Expression,
	Close: Token,
	Shape: Shape,
	HangCondition: boolean
): Header
	local KeywordHasComments = Trivia.HasTrailingComments(Keyword, "All")
	local HungBinding = if Binding then HangBinding(Context, Binding, Shape, HangCondition, KeywordHasComments) else nil
	local FormattedCondition: Expression

	if HangCondition then
		local HangShape = Space.IncrementAdditionalIndent(Space.Reset(Shape))

		FormattedCondition = Trivia.AppendLeading(
			Rules.HangExpressionTrailingNewLine(Context, Condition, HangShape, nil),
			{Style.Indent(Context, HangShape)}
		)
	else
		FormattedCondition = Trivia.AppendTrailing(SingleLineCondition, {Style.NewLine()})
	end

	return {
		Keyword = Keyword,
		Binding = HungBinding,
		Condition = FormattedCondition,
		Close = Trivia.AppendLeading(Tokens.FormatEnd(Context, Close, true, Shape), {Style.Indent(Context, Shape)}),
	}
end

local function FormatElseIf(Context: Context, Node: Tree.ElseIf, Shape: Shape): Tree.ElseIf
	local LineShape = Space.Reset(Shape)
	local Condition = RemoveConditionParentheses(Node.Condition)
	local BindingHasComments = Node.Binding ~= nil and Trivia.ContainsComments(Node.Binding)
	local Binding = if Node.Binding then Rules.ConditionBinding(Context, Node.Binding, LineShape) else nil
	local BindingWidth = if Binding then Rules.ConditionBindingWidth(Binding) else 0
	local ElseIf = Tokens.FormatEnd(Context, Node.ElseIf, ShouldIndentFurther(Node.ElseIf.Leading, LineShape), LineShape)
	local SingleLineCondition = Rules.Expression(Context, Condition, Space.Add(LineShape, 7 + BindingWidth))

	-- 7 = "elseif ", 5 = " then"
	local SingleLineShape = Space.Add(LineShape, 12 + BindingWidth + #Tree.Print(Trivia.Strip(SingleLineCondition)))
	local ConditionHasComments = BindingHasComments or Trivia.ContainsComments(Condition)
	local ElseIfHasComments = Trivia.HasTrailingComments(Node.ElseIf, "All")
	local Multiline = Space.OverBudget(SingleLineShape)
		or ElseIfHasComments
		or Trivia.HasLeadingComments(Node.Then, "All")
		or ConditionHasComments

	local Keyword = Trivia.AppendTrailing(ElseIf, {Style.Spaces(1)})
	local Formatted = {
		Keyword = Keyword,
		Binding = Binding,
		Condition = SingleLineCondition,
		Close = Tokens.FormatSymbol(Context, Node.Then, " then", LineShape),
	} :: Header

	if Multiline then
		if not Binding or ElseIfHasComments then
			Keyword = Trivia.AppendTrailing(ElseIf, {Style.NewLine()})
		end

		local HangCondition = not Binding or Space.OverBudget(SingleLineShape) or ConditionHasComments

		Formatted = FormatMultilineCondition(
			Context,
			Keyword,
			Binding,
			Condition,
			SingleLineCondition,
			Node.Then,
			LineShape,
			HangCondition
		)
	end

	return {
		Kind = "ElseIf",
		ElseIf = Trivia.AppendLeading(Formatted.Keyword, {Style.Indent(Context, LineShape)}),
		Binding = Formatted.Binding,
		Condition = Formatted.Condition,
		Then = Trivia.AppendTrailing(Formatted.Close, {Style.NewLine()}),
		Body = Rules.Block(Context, Node.Body, Space.IncrementBlockIndent(LineShape)),
	}
end

-- An `if` guard: `if condition then return value end`, with no `elseif` or `else` and no comments inside.
local function IsIfGuard(Node: Tree.If): boolean
	return #Node.ElseIfs == 0
		and Node.ElseBody == nil
		and Shapes.IsBlockSimple(Node.Body)
		and not Trivia.ContainsComments(Node.Body)
		and not Trivia.ContainsComments(Node.Then)
end

-- An `if` guard on one line, with its single statement between single spaces.
local function CollapseIf(
	Context: Context,
	Node: Tree.If,
	Head: Header,
	Shape: Shape,
	SingleLineShape: Shape
): Tree.If
	local Spaced = {Style.Spaces(1)}
	local Body = {Kind = "Block", Statements = {}, Semicolons = {}} :: Tree.Block

	if Node.Body.Statements[1] then
		local Statement = Rules.StatementNoTrivia(Context, Node.Body.Statements[1], SingleLineShape)

		Body.Statements[1] = Trivia.WithTrailing(Trivia.WithLeading(Statement, Spaced), Spaced)
	elseif Node.Body.Last then
		local Last = Rules.LastStatementNoTrivia(Context, Node.Body.Last, SingleLineShape)

		Body.Last = Trivia.WithTrailing(Trivia.WithLeading(Last, Spaced), Spaced)
	end

	return {
		Kind = "If",
		If = Trivia.AppendLeading(Head.Keyword, {Style.Indent(Context, Shape)}),
		Binding = Head.Binding,
		Condition = Head.Condition,
		Then = Head.Close,
		Body = Body,
		ElseIfs = Node.ElseIfs,
		End = Trivia.AppendTrailing(Tokens.FormatEnd(Context, Node.End, true, Shape), {Style.NewLine()}),
	}
end

local function FormatIf(Context: Context, Node: Tree.If, Shape: Shape): Tree.If
	local Leading = {Style.Indent(Context, Shape)}
	local Trailing = {Style.NewLine()}
	local Condition = RemoveConditionParentheses(Node.Condition)
	local BindingHasComments = Node.Binding ~= nil and Trivia.ContainsComments(Node.Binding)
	local Binding = if Node.Binding then Rules.ConditionBinding(Context, Node.Binding, Shape) else nil
	local BindingWidth = if Binding then Rules.ConditionBindingWidth(Binding) else 0

	-- 3 = "if ", 5 = " then"
	local SingleLineCondition = Rules.Expression(Context, Condition, Space.Add(Shape, 8 + BindingWidth))
	local SingleLineShape = Space.Add(Shape, 8 + BindingWidth + #Tree.Print(Trivia.Strip(SingleLineCondition)))
	local ConditionHasComments = BindingHasComments or Trivia.ContainsComments(Condition)
	local IfHasComments = Trivia.HasTrailingComments(Node.If, "All")
	local Multiline = Space.OverBudget(SingleLineShape)
		or IfHasComments
		or Trivia.HasLeadingComments(Node.Then, "All")
		or ConditionHasComments

	local Head = {
		Keyword = Tokens.FormatSymbol(Context, Node.If, "if ", Shape),
		Binding = Binding,
		Condition = SingleLineCondition,
		Close = Tokens.FormatSymbol(Context, Node.Then, " then", Shape),
	} :: Header

	if not Multiline and IsIfGuard(Node) and Style.CollapseSimpleConditional(Context, Node) then
		local Collapsed = CollapseIf(Context, Node, Head, Shape, SingleLineShape)

		if not Space.OverBudget(Space.Add(Shape, #Tree.Print(Trivia.Strip(Collapsed)))) then
			return Collapsed
		end
	end

	if Multiline then
		local Keyword = Head.Keyword

		if not Binding or IfHasComments then
			Keyword = Trivia.AppendTrailing(Tokens.FormatSymbol(Context, Node.If, "if", Shape), Trailing)
		end

		local HangCondition = not Binding or Space.OverBudget(SingleLineShape) or ConditionHasComments

		Head = FormatMultilineCondition(
			Context,
			Keyword,
			Binding,
			Condition,
			SingleLineCondition,
			Node.Then,
			Shape,
			HangCondition
		)
	end

	local BlockShape = Space.IncrementBlockIndent(Space.Reset(Shape))
	local ElseIfs: {Tree.ElseIf} = {}

	for _, ElseIf in Node.ElseIfs do
		table.insert(ElseIfs, FormatElseIf(Context, ElseIf, Shape))
	end

	local Else: Token? = nil
	local ElseBody: Tree.Block? = nil

	if Node.Else and Node.ElseBody then
		local Formatted = Tokens.FormatEnd(Context, Node.Else, ShouldIndentFurther(Node.Else.Leading, Shape), Shape)

		Else = Trivia.AppendTrailing(Trivia.AppendLeading(Formatted, Leading), Trailing)
		ElseBody = Rules.Block(Context, Node.ElseBody, BlockShape)
	end

	local End = Tokens.FormatEnd(Context, Node.End, true, Shape)

	return {
		Kind = "If",
		If = Trivia.AppendLeading(Head.Keyword, Leading),
		Binding = Head.Binding,
		Condition = Head.Condition,
		Then = Trivia.AppendTrailing(Head.Close, Trailing),
		Body = Rules.Block(Context, Node.Body, BlockShape),
		ElseIfs = ElseIfs,
		Else = Else,
		ElseBody = ElseBody,
		End = Trivia.AppendTrailing(Trivia.AppendLeading(End, Leading), Trailing),
	}
end

local function FormatNumericFor(Context: Context, Node: Tree.NumericFor, Shape: Shape): Tree.NumericFor
	local Leading = {Style.Indent(Context, Shape)}
	local Trailing = {Style.NewLine()}
	local Index = Node.Index
	local For = Tokens.FormatSymbol(Context, Node.For, "for ", Shape)
	local Do = Tokens.FormatSymbol(Context, Node.Do, " do", Shape)
	local End = Tokens.FormatEnd(Context, Node.End, true, Shape)

	return {
		Kind = "NumericFor",
		For = Trivia.AppendLeading(For, Leading),
		Index = {
			Kind = "Parameter",
			Name = Tokens.Format(Context, Index.Name, Shape),
			Type = if Index.Type then Rules.TypeSpecifier(Context, Index.Type, Shape) else nil,
		},
		Equal = Tokens.FormatSymbol(Context, Node.Equal, " = ", Shape),
		Start = Rules.Expression(Context, Node.Start, Shape),
		StartComma = Tokens.FormatSymbol(Context, Node.StartComma, ", ", Shape),
		Limit = Rules.Expression(Context, Node.Limit, Shape),
		StepComma = if Node.StepComma then Tokens.FormatSymbol(Context, Node.StepComma, ", ", Shape) else nil,
		Step = if Node.Step then Rules.Expression(Context, Node.Step, Shape) else nil,
		Do = Trivia.AppendTrailing(Do, Trailing),
		Body = Rules.Block(Context, Node.Body, Space.IncrementBlockIndent(Space.Reset(Shape))),
		End = Trivia.AppendTrailing(Trivia.AppendLeading(End, Leading), Trailing),
	}
end

local function FormatRepeat(Context: Context, Node: Tree.Repeat, Shape: Shape): Tree.Repeat
	local Leading = {Style.Indent(Context, Shape)}
	local Trailing = {Style.NewLine()}
	local Repeat = Tokens.FormatSymbol(Context, Node.Repeat, "repeat", Shape)
	local Until = Tokens.FormatSymbol(Context, Node.Until, "until ", Shape)
	local Condition = RemoveConditionParentheses(Node.Condition)

	-- 6 = "until "
	local ConditionShape = Space.Add(Shape, 6)
	local Multiline = Space.OverBudget(Space.Add(ConditionShape, #Tree.Print(Trivia.Strip(Condition))))
		or Trivia.HasInlineComments(Condition)

	return {
		Kind = "Repeat",
		Repeat = Trivia.AppendTrailing(Trivia.AppendLeading(Repeat, Leading), Trailing),
		Body = Rules.Block(Context, Node.Body, Space.IncrementBlockIndent(Space.Reset(Shape))),
		Until = Trivia.AppendLeading(Until, Leading),
		Condition = if Multiline
			then Rules.HangExpressionTrailingNewLine(
				Context,
				Condition,
				Space.IncrementAdditionalIndent(ConditionShape),
				nil
			)
			else Trivia.AppendTrailing(Rules.Expression(Context, Condition, ConditionShape), Trailing),
	}
end

local function FormatWhile(Context: Context, Node: Tree.While, Shape: Shape): Tree.While
	local Leading = {Style.Indent(Context, Shape)}
	local Trailing = {Style.NewLine()}
	local Condition = RemoveConditionParentheses(Node.Condition)
	local BindingHasComments = Node.Binding ~= nil and Trivia.ContainsComments(Node.Binding)
	local Binding = if Node.Binding then Rules.ConditionBinding(Context, Node.Binding, Shape) else nil
	local BindingWidth = if Binding then Rules.ConditionBindingWidth(Binding) else 0

	-- 6 = "while ", 3 = " do"
	local SingleLineCondition = Rules.Expression(Context, Condition, Space.Add(Shape, 6 + BindingWidth))
	local SingleLineShape = Space.Add(Shape, 9 + BindingWidth + #Tree.Print(Trivia.Strip(SingleLineCondition)))
	local ConditionHasComments = BindingHasComments or Trivia.ContainsComments(Condition)
	local WhileHasComments = Trivia.HasTrailingComments(Node.While, "All")
	local Multiline = Space.OverBudget(SingleLineShape)
		or WhileHasComments
		or Trivia.HasLeadingComments(Node.Do, "All")
		or ConditionHasComments

	local Head = {
		Keyword = Tokens.FormatSymbol(Context, Node.While, "while ", Shape),
		Binding = Binding,
		Condition = SingleLineCondition,
		Close = Tokens.FormatSymbol(Context, Node.Do, " do", Shape),
	} :: Header

	if Multiline then
		local Keyword = Head.Keyword

		if not Binding or WhileHasComments then
			Keyword = Trivia.AppendTrailing(Tokens.FormatSymbol(Context, Node.While, "while", Shape), Trailing)
		end

		local HangCondition = not Binding or Space.OverBudget(SingleLineShape) or ConditionHasComments

		Head = FormatMultilineCondition(
			Context,
			Keyword,
			Binding,
			Condition,
			SingleLineCondition,
			Node.Do,
			Shape,
			HangCondition
		)
	end

	local End = Tokens.FormatEnd(Context, Node.End, true, Shape)

	return {
		Kind = "While",
		While = Trivia.AppendLeading(Head.Keyword, Leading),
		Binding = Head.Binding,
		Condition = Head.Condition,
		Do = Trivia.AppendTrailing(Head.Close, Trailing),
		Body = Rules.Block(Context, Node.Body, Space.IncrementBlockIndent(Space.Reset(Shape))),
		End = Trivia.AppendTrailing(Trivia.AppendLeading(End, Leading), Trailing),
	}
end

function Rules.RemoveConditionParentheses(Node: Expression): Expression
	return RemoveConditionParentheses(Node)
end

function Rules.Statement(Context: Context, Node: Tree.Statement, Shape: Shape): Tree.Statement
	if not Style.ShouldFormat(Context, Node) then
		return Node
	end

	if Node.Kind == "Assignment" then
		return Rules.Assignment(Context, Node, Shape)
	elseif Node.Kind == "CompoundAssignment" then
		return Rules.CompoundAssignment(Context, Node, Shape)
	elseif Node.Kind == "Call" then
		local Call = Trivia.AppendLeading(Rules.Call(Context, Node, Shape), {Style.Indent(Context, Shape)})

		return Trivia.AppendTrailing(Call, {Style.NewLine()})
	elseif Node.Kind == "Do" then
		return FormatDo(Context, Node, Shape)
	elseif Node.Kind == "FunctionDeclaration" then
		return Rules.FunctionDeclaration(Context, Node, Shape)
	elseif Node.Kind == "GenericFor" then
		return FormatGenericFor(Context, Node, Shape)
	elseif Node.Kind == "If" then
		return FormatIf(Context, Node, Shape)
	elseif Node.Kind == "Local" then
		return Rules.Local(Context, Node, Shape)
	elseif Node.Kind == "LocalFunction" then
		return Rules.LocalFunction(Context, Node, Shape)
	elseif Node.Kind == "NumericFor" then
		return FormatNumericFor(Context, Node, Shape)
	elseif Node.Kind == "Repeat" then
		return FormatRepeat(Context, Node, Shape)
	elseif Node.Kind == "While" then
		return FormatWhile(Context, Node, Shape)
	elseif Node.Kind == "TypeDeclaration" then
		return Rules.TypeDeclaration(Context, Node, Shape)
	end

	return Rules.TypeFunction(Context, Node, Shape)
end

function Rules.StatementNoTrivia(Context: Context, Node: Tree.Statement, Shape: Shape): Tree.Statement
	if Node.Kind == "Local" then
		return Rules.LocalNoTrivia(Context, Node, Shape)
	elseif Node.Kind == "Assignment" then
		return Rules.AssignmentNoTrivia(Context, Node, Shape)
	elseif Node.Kind == "Call" then
		return Rules.Call(Context, Node, Shape)
	end

	error(`StatementNoTrivia: a {Node.Kind} statement is never collapsed`)
end

return {}
