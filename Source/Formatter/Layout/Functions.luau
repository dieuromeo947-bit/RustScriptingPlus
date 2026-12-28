--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Lays out functions and calls the way StyLua does: anonymous functions, `function` and `local`/`const
        function` declarations, function bodies with their parameters (collapsing simple bodies onto one line),
        and call chains with their arguments (dropping or adding parentheses, and choosing one line or many).

    Design Notes:
        A parameter and its type are one node here, while StyLua lays out the names as a list and the types
        beside them; so names are laid out as name-only parameters (that is what StyLua measures and moves
        comments around) and the laid-out types are put back into them afterwards.
]]

local Lists = require("./Lists")
local Rules = require("./Rules")
local Measure = require("./Measure")
local Shapes = require("./Shapes")
local Space = require("./Space")
local Style = require("./Style")
local Tokens = require("./Tokens")
local Tree = require("@Formatter/Syntax/Tree")
local Trivia = require("./Trivia")

type Context = Style.Context
type Shape = Space.Shape
type Token = Tree.Token
type List<T> = Tree.List<T>
type Expression = Tree.Expression
type Parameter = Tree.Parameter

-- What the multiline heuristic has seen among the arguments so far.
type ArgumentState = "None" | "SeenMultiline" | "StandardAfterMultiline"

-- Nodes searched for a nested function.
type NestedNode = Expression | Tree.Suffix | Tree.ArgumentList

local function IsIndex(Suffix: Tree.Suffix?): boolean
	return Suffix ~= nil and (Suffix.Kind == "BracketIndex" or Suffix.Kind == "DotIndex")
end

-- Block shape

local function IsBlockEmpty(Block: Tree.Block): boolean
	return #Block.Statements == 0 and Block.Last == nil
end

local function ContainsNestedFunction(Node: NestedNode): boolean
	if Node.Kind == "Function" then
		return true
	elseif Node.Kind == "Call" or Node.Kind == "Index" then
		for _, Suffix in Node.Suffixes do
			if ContainsNestedFunction(Suffix) then
				return true
			end
		end

		return ContainsNestedFunction(Node.Prefix)
	elseif Node.Kind == "Table" then
		for _, Field in Node.Fields.Items do
			if Field.Kind == "KeyField" then
				if ContainsNestedFunction(Field.Key) or ContainsNestedFunction(Field.Value) then
					return true
				end
			elseif ContainsNestedFunction(Field.Value) then
				return true
			end
		end
	elseif Node.Kind == "ArgumentList" then
		for _, Argument in Node.Arguments.Items do
			if ContainsNestedFunction(Argument) then
				return true
			end
		end
	elseif Node.Kind == "AnonymousCall" or Node.Kind == "MethodCall" then
		return ContainsNestedFunction(Node.Args)
	elseif Node.Kind == "BracketIndex" then
		return ContainsNestedFunction(Node.Key)
	elseif Node.Kind == "Binary" then
		return ContainsNestedFunction(Node.Left) or ContainsNestedFunction(Node.Right)
	elseif Node.Kind == "Parentheses" then
		return ContainsNestedFunction(Node.Inner)
	elseif Node.Kind == "Unary" then
		return ContainsNestedFunction(Node.Operand)
	elseif Node.Kind == "TypeAssertion" then
		return ContainsNestedFunction(Node.Value)
	end

	return false
end

local function AnyContainsNestedFunction(Expressions: {Expression}): boolean
	for _, Expression in Expressions do
		if ContainsNestedFunction(Expression) then
			return true
		end
	end

	return false
end

-- For a simple block only.
local function BlockContainsNestedFunction(Block: Tree.Block): boolean
	local Statement = Block.Statements[1]

	if Statement then
		if Statement.Kind == "Assignment" then
			if AnyContainsNestedFunction(Statement.Targets.Items) or AnyContainsNestedFunction(Statement.Values.Items) then
				return true
			end
		elseif Statement.Kind == "Local" then
			if AnyContainsNestedFunction(Statement.Values.Items) then
				return true
			end
		elseif Statement.Kind == "Call" and ContainsNestedFunction(Statement) then
			return true
		end
	end

	local Last = Block.Last

	return Last ~= nil and Last.Kind == "Return" and AnyContainsNestedFunction(Last.Values.Items)
end

-- Arguments

-- A single-line comment, or a block comment whose text spans several lines.
local function IsForcingComment(Item: Tree.Trivia): boolean
	if Item.Kind == "Comment" then
		return true
	elseif Item.Kind ~= "BlockComment" then
		return false
	end

	local Opening = string.match(Item.Text, "^%-%-%[=*%[") :: string

	return #Space.Lines(string.sub(Item.Text, #Opening + 1, -(#Opening - 1))) > 1
end

local function HasForcingComment(List: {Tree.Trivia}): boolean
	for _, Item in List do
		if IsForcingComment(Item) then
			return true
		end
	end

	return false
end

-- Whether comments between the parentheses force one argument per line.
local function ArgumentsContainComments(Arguments: Tree.ArgumentList): boolean
	if Trivia.HasTrailingComments(Arguments.Open, "Single") or Trivia.HasLeadingComments(Arguments.Close, "Single") then
		return true
	end

	for Position, Argument in Arguments.Arguments.Items do
		local Separator = Arguments.Arguments.Separators[Position]

		if
			HasForcingComment(Trivia.Leading(Argument))
			or HasForcingComment(Trivia.Trailing(Argument))
			or Trivia.HasInlineComments(Argument)
			or (Separator and (HasForcingComment(Separator.Leading) or HasForcingComment(Separator.Trailing)))
		then
			return true
		end
	end

	return false
end

-- How many tables in Node are laid out over several lines.
local function BrokenTables(Node: unknown): number
	local Count = 0

	Tree.EachToken(Node, function(Token: Token)
		if Token.Text == "{" and Trivia.ContainsNewLine(Token.Trailing) then
			Count += 1
		end
	end)

	return Count
end

-- StyLua's heuristic for putting parenthesised arguments one per line: when they do not fit on the line, or when
-- a multiline table or function is followed by a plain argument and then another multiline one.
local function ArgumentsNeedMultiline(Context: Context, Arguments: List<Expression>, Shape: Shape): boolean
	if #Arguments.Items == 0 or Shape.Simple then
		return false
	end

	local Padding = Style.CallPadding(Context)
	local Line = Space.Add(Shape, 1 + Padding)
	local State: ArgumentState = "None"
	-- Each argument is tried where it would sit with one argument per line: a table in it breaks in the trial only
	-- when it would break there too, so the choice is the same when the output is formatted again.
	local OwnLine = Space.Reset(Space.IncrementAdditionalIndent(Shape))
	local TrialShape = Space.WithInfiniteWidth(Space.WithSimpleHeuristics(OwnLine))

	for Position, Source in Arguments.Items do
		local Argument = Rules.Expression(Context, Source, TrialShape)

		-- An argument too wide for its own line is hung there, which can break a table in it that then stays
		-- broken when formatted again; it is judged as hung then.
		if
			Shapes.CanHangExpression(Source)
			and Space.OverBudget(Space.Add(OwnLine, #Tree.Print(Trivia.Strip(Argument))))
		then
			local Hung = Rules.HangExpression(Context, Source, OwnLine, 1)

			if BrokenTables(Hung) > BrokenTables(Argument) then
				Argument = Hung
			end
		end

		if Argument.Kind == "Function" then
			if Rules.ShouldCollapseFunctionBody(Context, Argument.Body) then
				Line = Space.Add(Line, #Tree.Print(Argument))
			else
				if State == "StandardAfterMultiline" then
					return true
				elseif State == "None" then
					State = "SeenMultiline"
				end

				Line = Space.TakeFirstLine(Line, Argument)

				if Space.OverBudget(Line) then
					return true
				end

				-- The `end` on its own line.
				Line = Space.Add(Space.Reset(Line), 3)
			end
		elseif Argument.Kind == "Table" then
			if Trivia.ContainsNewLine(Argument.Open.Trailing) then
				if State == "StandardAfterMultiline" then
					return true
				end

				Line = Space.TakeFirstLine(Line, Argument)

				if Space.OverBudget(Line) then
					return true
				elseif State == "None" then
					State = "SeenMultiline"
				end

				-- The `}` on its own line.
				Line = Space.Add(Space.Reset(Line), 1)
			else
				Line = Space.Add(Line, #Tree.Print(Argument))
			end
		else
			if State == "SeenMultiline" then
				State = "StandardAfterMultiline"
			end

			if
				Argument.Kind ~= "Parentheses"
				and Argument.Kind ~= "Unary"
				and Argument.Kind ~= "Binary"
				and #Arguments.Items > 1
				and string.find(string.match(Tree.Print(Argument), "^%s*(.-)%s*$") :: string, "\n", 1, true)
			then
				return true
			elseif Space.OverBudget(Space.TakeFirstLine(Line, Argument)) then
				return true
			end

			Line = Space.TakeLastLine(Line, Argument)
		end

		if Space.OverBudget(Line) then
			return true
		end

		local Separator = Arguments.Separators[Position]

		if Separator then
			-- `, ` and any comments after the comma.
			local Width = 2

			for _, Item in Separator.Trailing do
				if Trivia.IsComment(Item) then
					Width += #Item.Text
				end
			end

			Line = Space.Add(Line, Width)
		end
	end

	return Space.OverBudget(Space.Add(Line, 1 + Padding))
end

-- One argument on its own line: on one line if it fits, hung at its operators otherwise.
local function FormatArgumentMultiline(Context: Context, Argument: Expression, Shape: Shape): Expression
	local Unbounded = Rules.Expression(Context, Argument, Space.WithInfiniteWidth(Shape))

	if
		Trivia.HasInlineComments(Argument)
		or Space.OverBudget(Space.Add(Shape, #Tree.Print(Trivia.Strip(Unbounded))))
	then
		if Shapes.CanHangExpression(Argument) then
			return Rules.HangExpression(Context, Argument, Shape, 1)
		end

		return Rules.Expression(Context, Argument, Shape)
	end

	return Unbounded
end

-- A string or table argument put inside parentheses, its trailing comments moved after the `)`.
local function Parenthesize(Context: Context, Argument: Expression, Shape: Shape): Tree.ArgumentList
	local Padding = Style.CallPadding(Context)
	local Formatted, Comments = Trivia.TakeTrailingComments(Rules.Expression(Context, Argument, Space.Add(Shape, 1 + Padding)))

	return {
		Kind = "ArgumentList",
		Open = Tokens.Symbol("(", {}, {Style.Spaces(Padding)}),
		Arguments = {Kind = "List", Items = {Formatted}, Separators = {}},
		Close = Tokens.Symbol(")", {Style.Spaces(Padding)}, Comments),
	}
end

-- KeepParentheses: an index or method call follows, so a string or table argument keeps its parentheses.
local function FormatArguments(Context: Context, Arguments: Tree.Arguments, Shape: Shape, KeepParentheses: boolean): Tree.Arguments
	local Mode = Context.Options.CallParentheses

	if Arguments.Kind == "Literal" then
		if Mode == "Input" or (Style.OmitStringParentheses(Context) and not KeepParentheses) then
			local Literal = {Kind = "Literal", Token = Tokens.Format(Context, Arguments.Token, Shape)} :: Tree.Literal

			return Trivia.AppendLeading(Literal, {Style.Spaces(1)})
		end

		return Parenthesize(Context, Arguments, Shape)
	elseif Arguments.Kind == "Table" then
		if Mode == "Input" or (Style.OmitTableParentheses(Context) and not KeepParentheses) then
			return Trivia.AppendLeading(Rules.Table(Context, Arguments, Shape), {Style.Spaces(1)})
		end

		return Parenthesize(Context, Arguments, Shape)
	end

	local Source = Arguments.Arguments
	local First = Source.Items[1]

	if
		Mode ~= "Input"
		and (Style.OmitStringParentheses(Context) or Style.OmitTableParentheses(Context))
		and #Source.Items == 1
		and not KeepParentheses
		and not Trivia.HasTrailingComments(Arguments.Open, "Single")
		and not Trivia.HasLeadingComments(Arguments.Close, "Single")
		and not Trivia.HasLeadingComments(First, "Single")
	then
		if First.Kind == "Literal" and First.Token.Kind == "String" and Style.OmitStringParentheses(Context) then
			return FormatArguments(Context, Trivia.AppendTrailing(First, Arguments.Close.Trailing), Shape, KeepParentheses)
		elseif First.Kind == "Table" and Style.OmitTableParentheses(Context) then
			return FormatArguments(Context, Trivia.AppendTrailing(First, Arguments.Close.Trailing), Shape, KeepParentheses)
		end
	end

	local ForceMultiline = ArgumentsContainComments(Arguments)
	local Multiline = ForceMultiline or ArgumentsNeedMultiline(Context, Source, Shape)
	-- A lone table hugs the parentheses instead: `call({` ... `})`.
	local HugTable = Multiline and not ForceMultiline and #Source.Items == 1 and First.Kind == "Table"

	if Multiline and not HugTable then
		local Open, List, Close = Lists.FormatContainedMultiline(
			Context,
			Arguments.Open,
			Source,
			Arguments.Close,
			FormatArgumentMultiline,
			Shape
		)

		return {Kind = "ArgumentList", Open = Open, Arguments = List, Close = Close}
	end

	local Open = Tokens.Format(Context, Arguments.Open, Shape)
	local Padding = if #Source.Items > 0 then Style.CallPadding(Context) else 0

	-- The padding goes right after `(`, before any comment there; a comment written after a space keeps that space.
	if Padding > 0 and not (Open.Trailing[1] and Trivia.IsWhitespace(Open.Trailing[1])) then
		local Trailing = table.clone(Open.Trailing)

		table.insert(Trailing, 1, Style.Spaces(Padding))
		Open = Trivia.WithTrailing(Open, Trailing)
	end

	if Trivia.HasTrailingComments(Open, "All") and #Source.Items > 0 then
		Open = Trivia.AppendTrailing(Open, {Style.Spaces(1)})
	end

	local List = Lists.Format(Context, Source, Space.Add(Shape, (if HugTable then 2 else 1) + Padding), Rules.Expression)

	-- StyLua drops the whitespace before each argument's leading comments, so blank lines are not kept.
	for Position, Argument in List.Items do
		local Leading = Trivia.Leading(Argument)
		local Start = 1

		while Leading[Start] and Trivia.IsWhitespace(Leading[Start]) do
			Start += 1
		end

		List.Items[Position] = Trivia.WithLeading(Argument, table.move(Leading, Start, #Leading, 1, {}))
	end

	return {
		Kind = "ArgumentList",
		Open = Open,
		Arguments = List,
		Close = Trivia.AppendLeading(Tokens.Format(Context, Arguments.Close, Shape), {Style.Spaces(Padding)}),
	}
end

-- Calls

-- Whether the prefix is short or capitalized enough to keep the first call of a hung chain on its line.
local function ShouldInlinePrefix(Context: Context, Prefix: Tree.Prefix): boolean
	local Text = Tree.Print(Trivia.Strip(Prefix))
	local First = string.byte(Text, 1) :: number

	return (First >= 65 and First <= 90) or #Text <= Context.Options.IndentWidth
end

-- Comments inside a suffix that force its chain to hang.
local function SuffixContainsComments(Suffix: Tree.Suffix): boolean
	if Suffix.Kind == "DotIndex" then
		return Trivia.HasTrailingComments(Suffix.Dot, "All") or Trivia.HasLeadingComments(Suffix.Name, "All")
	elseif Suffix.Kind == "MethodCall" then
		return Trivia.HasTrailingComments(Suffix.Colon, "Single")
	end

	return false
end

-- Whether comments within the chain force every call onto its own line.
local function ChainMustHang(Call: Tree.Call): boolean
	if Trivia.HasTrailingComments(Call.Prefix, "Single") then
		return true
	end

	local Suffixes = Call.Suffixes

	for Position, Suffix in Suffixes do
		if
			Trivia.HasLeadingComments(Suffix, "All")
			or SuffixContainsComments(Suffix)
			or (Position < #Suffixes and Trivia.HasTrailingComments(Suffix, "All"))
		then
			return true
		end
	end

	return false
end

-- Whether a call before the last one spans several lines.
local function HasMultilineInnerCall(Suffixes: {Tree.Suffix}): boolean
	local LastCall = 0

	for Position, Suffix in Suffixes do
		if Suffix.Kind == "AnonymousCall" or Suffix.Kind == "MethodCall" then
			LastCall = Position
		end
	end

	for Position = 1, LastCall - 1 do
		local Suffix = Suffixes[Position]

		if
			(Suffix.Kind == "AnonymousCall" or Suffix.Kind == "MethodCall")
			and string.find(Tree.Print(Trivia.Strip(Suffix)), "\n", 1, true)
		then
			return true
		end
	end

	return false
end

-- Functions

local function FormatParameterName(Context: Context, Parameter: Parameter, Shape: Shape): Parameter
	return {Kind = "Parameter", Name = Tokens.Format(Context, Parameter.Name, Shape)}
end

-- The parameter names on one line, without their types.
local function FormatSingleLineParameters(Context: Context, Parameters: List<Parameter>, Shape: Shape): List<Parameter>
	local Result = Lists.New<<Parameter>>()

	for Position, Parameter in Parameters.Items do
		local Separator = Parameters.Separators[Position]

		Result.Items[Position] = FormatParameterName(Context, Parameter, Shape)

		if Separator then
			Result.Separators[Position] = Tokens.Spaced(Tokens.FormatSymbol(Context, Separator, ",", Shape), false, true)
		end
	end

	return Result
end

local function ParametersContainComments(Parameters: List<Parameter>): boolean
	for Position, Parameter in Parameters.Items do
		local Separator = Parameters.Separators[Position]

		if (Separator and Trivia.TokenContainsComments(Separator)) or Trivia.ContainsComments(Parameter) then
			return true
		end
	end

	return false
end

-- Whether the parameters go one per line: they do not fit, or a type spans several lines among several parameters.
local function ParametersNeedMultiline(Context: Context, Body: Tree.FunctionBody, Shape: Shape, Collapse: boolean): boolean
	local Parameters = Body.Parameters

	if #Parameters.Items == 0 then
		return false
	end

	-- The names and `()`.
	local Width = #Tree.Print(FormatSingleLineParameters(Context, Parameters, Shape)) + 2
	local MultilineType = false
	local Specifiers: {Tree.TypeSpecifier} = {}

	for _, Parameter in Parameters.Items do
		if Parameter.Type then
			table.insert(Specifiers, Parameter.Type)
		end
	end

	if Body.ReturnType then
		table.insert(Specifiers, Body.ReturnType)
	end

	for _, Specifier in Specifiers do
		local Lines = Space.Lines(Tree.Print(Rules.TypeSpecifier(Context, Specifier, Shape)))

		Width += #(Lines[#Lines] or "")
		MultilineType = MultilineType or #Lines > 1
	end

	if MultilineType and #Parameters.Items > 1 then
		return true
	end

	if Collapse then
		-- ` end`
		Width += 4
	end

	return Space.OverBudget(Space.Add(Shape, Width))
end

-- A simple, non-empty block laid out on the function's first line, or nil when it does not fit there.
local function CollapseBlock(Context: Context, Block: Tree.Block, Shape: Shape): Tree.Block?
	local Collapsed: Tree.Block

	local Last = Block.Last

	if Last then
		local Formatted = Trivia.AppendTrailing(Rules.LastStatementNoTrivia(Context, Last, Shape), {Style.Spaces(1)})

		Collapsed = {Kind = "Block", Statements = {}, Semicolons = {}, Last = Formatted} :: Tree.Block
	else
		local Formatted = Trivia.AppendTrailing(Rules.StatementNoTrivia(Context, Block.Statements[1], Shape), {Style.Spaces(1)})

		Collapsed = {Kind = "Block", Statements = {Formatted}, Semicolons = {}} :: Tree.Block
	end

	if Space.OverBudget(Space.TakeFirstLine(Shape, Collapsed)) or Trivia.SpansMultipleLines(Collapsed) then
		return nil
	end

	return Collapsed
end

local function FormatFunctionName(Context: Context, Name: Tree.FunctionName, Shape: Shape): Tree.FunctionName
	local Names = Lists.New<<Token>>()

	for Position, Item in Name.Names.Items do
		local Separator = Name.Names.Separators[Position]

		Names.Items[Position] = Tokens.Format(Context, Item, Shape)

		if Separator then
			Names.Separators[Position] = Tokens.FormatSymbol(Context, Separator, ".", Shape)
		end
	end

	if Name.Colon and Name.Method then
		return {
			Kind = "FunctionName",
			Names = Names,
			Colon = Tokens.FormatSymbol(Context, Name.Colon, ":", Shape),
			Method = Tokens.Format(Context, Name.Method, Shape),
		}
	end

	return {Kind = "FunctionName", Names = Names}
end

-- Attributes of a declaration, each on its own line.
local function FormatDeclarationAttributes(Context: Context, Attributes: {Tree.Attribute}, Shape: Shape): {Tree.Attribute}
	local Result: {Tree.Attribute} = {}

	for _, Attribute in Attributes do
		local Formatted = Trivia.AppendLeading(Rules.Attribute(Context, Attribute, Shape), {Style.Indent(Context, Shape)})

		table.insert(Result, Trivia.AppendTrailing(Formatted, {Style.NewLine()}))
	end

	return Result
end

-- The width of the suffixes on one line, up to the first that spans lines.
local function SuffixesWidth(Context: Context, Suffixes: {Tree.Suffix}): number
	local Total = 0

	for Position, Suffix in Suffixes do
		local Width, OneLine = Measure(Context, "Suffix", Suffix, function(Unlimited: Shape): unknown
			return Rules.Suffix(Context, Suffix, Unlimited, Suffixes[Position + 1] ~= nil)
		end)

		if not OneLine then
			break
		end

		Total += Width
	end

	return Total
end

-- Rules

function Rules.AnonymousFunction(Context: Context, Node: Tree.Function, Shape: Shape): Tree.Function
	local Attributes: {Tree.Attribute} = {}

	for _, Attribute in Node.Attributes do
		table.insert(Attributes, Trivia.AppendTrailing(Rules.Attribute(Context, Attribute, Shape), {Style.Spaces(1)}))
	end

	local Function = Trivia.AppendTrailing(
		Tokens.FormatSymbol(Context, Node.Function, "function", Shape),
		{Style.DefinitionSpace(Context)}
	)

	return {
		Kind = "Function",
		Attributes = Attributes,
		Function = Function,
		Body = Rules.FunctionBody(Context, Node.Body, Space.Add(Shape, 8)),
	}
end

function Rules.CallSuffix(
	Context: Context,
	Suffix: Tree.AnonymousCall | Tree.MethodCall,
	Shape: Shape,
	KeepParentheses: boolean
): Tree.Suffix
	local CallSpace = {Style.CallSpace(Context)}

	if Suffix.Kind == "AnonymousCall" then
		local Args = FormatArguments(Context, Suffix.Args, Shape, KeepParentheses)

		return {Kind = "AnonymousCall", Args = Trivia.AppendLeading(Args, CallSpace)}
	end

	local Colon, Name = Rules.DotName(Context, Suffix.Colon, Suffix.Name, Shape)
	local Current = Space.Add(Shape, #Tree.Print(Colon) + #Tree.Print(Name))
	local TypeArguments: Tree.TypeInstantiation? = nil

	local Instantiation = Suffix.TypeArguments

	if Instantiation then
		local Formatted = Rules.TypeInstantiation(Context, Instantiation, Current)

		Current = Space.Add(Current, #Tree.Print(Trivia.Strip(Formatted)))
		TypeArguments = Formatted
	end

	local Args = FormatArguments(Context, Suffix.Args, Current, KeepParentheses)

	return {
		Kind = "MethodCall",
		Colon = Colon,
		Name = Name,
		TypeArguments = TypeArguments,
		Args = Trivia.AppendLeading(Args, CallSpace),
	}
end

function Rules.Call(Context: Context, Call: Tree.Call, Shape: Shape): Tree.Call
	local Suffixes = Call.Suffixes
	local Prefix = Rules.Prefix(Context, Call.Prefix, Shape, SuffixesWidth(Context, Suffixes))
	local MustHang = ChainMustHang(Call)
	local CallCount = 0
	local IndexOrMethodCount = 0

	-- Calls through an index or method (`a.b()`, `a:b()`), not `a()()`.
	for Position, Suffix in Suffixes do
		if Suffix.Kind == "MethodCall" or (IsIndex(Suffix) and Suffixes[Position + 1] ~= nil and Suffixes[Position + 1].Kind == "AnonymousCall") then
			CallCount += 1
		end

		if Suffix.Kind == "MethodCall" or IsIndex(Suffix) then
			IndexOrMethodCount += 1
		end
	end

	local KeepFirstCallInlined = false
	local ShouldHang = false

	if CallCount > 1 then
		-- Hang when the chain does not fit, or when a call before the last spans several lines. A suffix that
		-- breaks a table when hung is judged as hung: the table then stays broken when formatted again.
		local Trial: {Tree.Suffix} = {}
		local HungShape = Space.IncrementAdditionalIndent(Space.Reset(Shape))

		for _, Suffix in Suffixes do
			local Laid = Rules.Suffix(Context, Suffix, Shape, false)
			local Hung = Rules.Suffix(Context, Suffix, HungShape, false)

			if BrokenTables(Hung) > BrokenTables(Laid) then
				Laid = Hung
			end

			table.insert(Trial, Laid)
		end

		KeepFirstCallInlined = ShouldInlinePrefix(Context, Call.Prefix)
			and not Space.TestOverBudget(Space.TakeLastLine(Shape, Trivia.StripLeading(Prefix)), Trial[1])

		local TrialCall = {Kind = "Call", Prefix = Prefix, Suffixes = Trial} :: Tree.Call

		if Space.OverBudget(Space.TakeFirstLine(Shape, Trivia.Strip(TrialCall))) then
			ShouldHang = true
		elseif KeepFirstCallInlined and IndexOrMethodCount == 2 then
			ShouldHang = false
		else
			ShouldHang = HasMultilineInnerCall(Trial)
		end
	end

	local Current = Space.TakeLastLine(Shape, Trivia.StripLeading(Prefix))
	local Formatted: {Tree.Suffix} = {}
	-- The prefix counts as an index, so `A()` does not hang.
	local PreviousWasIndex = true

	for Position, Suffix in Suffixes do
		local Next = Suffixes[Position + 1]
		local WillHang = MustHang
			or (
				ShouldHang
				and (Suffix.Kind == "MethodCall" or (IsIndex(Suffix) and Next ~= nil and Next.Kind == "AnonymousCall"))
				and not (KeepFirstCallInlined and Position == 1)
			)
		local SuffixShape = Current

		-- A call after a hung index is indented with it.
		if
			WillHang
			or (
				ShouldHang
				and PreviousWasIndex
				and Suffix.Kind == "AnonymousCall"
				and not (KeepFirstCallInlined and Position == 2)
			)
		then
			Current = Space.Reset(Current)
			SuffixShape = Space.IncrementAdditionalIndent(Current)
		end

		local KeepParentheses = IsIndex(Next) or (Next ~= nil and Next.Kind == "MethodCall")
		local Result = Rules.Suffix(Context, Suffix, SuffixShape, KeepParentheses)
		local Previous = Formatted[#Formatted]
		-- A single-line comment before the call would comment out its `(`, so the call hangs after it.
		local PreviousEndsInComment = Previous ~= nil and Trivia.HasTrailingComments(Previous, "Single")

		if WillHang and not (PreviousWasIndex and Result.Kind == "AnonymousCall" and not PreviousEndsInComment) then
			Result = Trivia.PrependNewLineIndent(Context, Result, SuffixShape)
		end

		PreviousWasIndex = IsIndex(Result)
		Current = Space.TakeLastLine(Current, Result)
		table.insert(Formatted, Result)
	end

	return {Kind = "Call", Prefix = Prefix, Suffixes = Formatted}
end

function Rules.ShouldCollapseFunctionBody(Context: Context, Body: Tree.FunctionBody): boolean
	local Block = Body.Body

	if
		Trivia.HasTrailingComments(Body.Close, "All")
		or Trivia.HasLeadingComments(Body.End, "All")
		or Trivia.ContainsComments(Block)
	then
		return false
	end

	return (IsBlockEmpty(Block) and Style.CollapseEmptyFunction(Context, Body))
		or (Shapes.IsBlockSimple(Block) and Style.CollapseSimpleFunction(Context, Body) and not BlockContainsNestedFunction(Block))
end

function Rules.FunctionBody(Context: Context, Body: Tree.FunctionBody, Shape: Shape): Tree.FunctionBody
	local EndIndent = Style.Indent(Context, Shape)
	local Collapse = Rules.ShouldCollapseFunctionBody(Context, Body)
	local Source = Body.Parameters
	local MultilineParameters = ParametersContainComments(Source) or ParametersNeedMultiline(Context, Body, Shape, Collapse)
	local Generics = if Body.Generics then Rules.GenericDeclaration(Context, Body.Generics, Shape) else nil
	local Start = if Generics then Space.Add(Shape, #Tree.Print(Generics)) else Shape
	local Open: Token, Names: List<Parameter>, Close: Token

	if MultilineParameters then
		Open, Names, Close = Lists.FormatContainedMultiline(Context, Body.Open, Source, Body.Close, FormatParameterName, Start)
	else
		Open = Tokens.Format(Context, Body.Open, Start)
		Names = FormatSingleLineParameters(Context, Source, Start)
		Close = Tokens.Format(Context, Body.Close, Start)
	end

	local TypeShape = if MultilineParameters then Space.IncrementAdditionalIndent(Start) else Start
	local Parameters = {Kind = "List", Items = {}, Separators = Names.Separators} :: List<Parameter>
	local TypesWidth = 0

	for Position, Parameter in Source.Items do
		local Type: Tree.TypeSpecifier? = nil

		local Specifier = Parameter.Type

		if Specifier then
			Type = Rules.TypeSpecifier(Context, Specifier, TypeShape)
			TypesWidth += #Tree.Print(Type)
		end

		Parameters.Items[Position] = {Kind = "Parameter", Name = Names.Items[Position].Name, Type = Type}
	end

	local ReturnType = if Body.ReturnType then Rules.TypeSpecifier(Context, Body.ReturnType, Start) else nil
	local Block: Tree.Block? = nil

	if not MultilineParameters and Collapse then
		if IsBlockEmpty(Body.Body) then
			Block = {Kind = "Block", Statements = {}, Semicolons = {}} :: Tree.Block
		else
			-- After the parameters, their parentheses and their types.
			local ReturnWidth = if ReturnType then #Tree.Print(ReturnType) else 0
			local BlockShape = Space.Add(Space.TakeFirstLine(Start, Names), 2 + TypesWidth + ReturnWidth)

			Block = CollapseBlock(Context, Body.Body, BlockShape)
		end
	end

	local SingleLine = Block ~= nil
	local LineEnd = {if SingleLine then Style.Spaces(1) else Style.NewLine()}

	if ReturnType then
		ReturnType = Trivia.AppendTrailing(ReturnType, LineEnd)
	else
		Close = Trivia.AppendTrailing(Close, LineEnd)
	end

	local End = Tokens.FormatEnd(Context, Body.End, true, Start)

	if not SingleLine then
		End = Trivia.AppendLeading(End, {EndIndent})
	end

	return {
		Kind = "FunctionBody",
		Generics = Generics,
		Open = Open,
		Parameters = Parameters,
		Close = Close,
		ReturnType = ReturnType,
		Body = Block or Rules.Block(Context, Body.Body, Space.IncrementBlockIndent(Space.Reset(Start))),
		End = End,
	}
end

function Rules.FunctionDeclaration(Context: Context, Node: Tree.FunctionDeclaration, Shape: Shape): Tree.FunctionDeclaration
	local Function = Trivia.AppendLeading(Tokens.Spaced(Tokens.FormatSymbol(Context, Node.Function, "function", Shape), false, true), {Style.Indent(Context, Shape)})
	local Name = Trivia.AppendTrailing(FormatFunctionName(Context, Node.Name, Shape), {Style.DefinitionSpace(Context)})
	-- `function ` and the name.
	local BodyShape = Space.Add(Shape, 9 + #Tree.Print(Trivia.Strip(Name)))

	return {
		Kind = "FunctionDeclaration",
		Attributes = FormatDeclarationAttributes(Context, Node.Attributes, Shape),
		Function = Function,
		Name = Name,
		Body = Trivia.AppendTrailing(Rules.FunctionBody(Context, Node.Body, BodyShape), {Style.NewLine()}),
	}
end

function Rules.LocalFunction(Context: Context, Node: Tree.LocalFunction, Shape: Shape): Tree.LocalFunction
	local Keyword = Trivia.AppendLeading(Tokens.Spaced(Tokens.FormatSymbol(Context, Node.Keyword, Node.Keyword.Text, Shape), false, true), {Style.Indent(Context, Shape)})
	local Name = Trivia.AppendTrailing(Tokens.Format(Context, Node.Name, Shape), {Style.DefinitionSpace(Context)})
	-- `local ` or `const `, `function ` and the name.
	local BodyShape = Space.Add(Shape, 6 + 9 + #Tree.Print(Trivia.Strip(Name)))

	return {
		Kind = "LocalFunction",
		Attributes = FormatDeclarationAttributes(Context, Node.Attributes, Shape),
		Keyword = Keyword,
		Function = Tokens.Spaced(Tokens.FormatSymbol(Context, Node.Function, "function", Shape), false, true),
		Name = Name,
		Body = Trivia.AppendTrailing(Rules.FunctionBody(Context, Node.Body, BodyShape), {Style.NewLine()}),
	}
end

return {}
