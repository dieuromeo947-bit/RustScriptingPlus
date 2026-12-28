--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Reads the literal table a `.config` ModuleScript returns, without running it.
        Knows only the table-constructor subset of Luau; it does not interpret what the fields mean.

    Invariants:
        - Fields keep source order; a later field with the same key wins, as in a Luau table.
        - A value that is not a plain string or table constructor (a number, a call, a concatenation) is `false`.
        - Source that is not `return {...}`, or holds an unterminated string, comment or table, has no table.
]]

export type ConfigValue = string | ConfigTable | false

export type ConfigTable = {ConfigField}

export type ConfigField = {
	Key: string,
	Value: ConfigValue,
}

type Token = {
	Kind: "String" | "Name" | "Symbol" | "Other",
	Text: string,
}

type Parser = {
	Tokens: {Token},
	Position: number,
	Failed: boolean,
}

local SimpleEscapes = {
	["a"] = "\a",
	["b"] = "\b",
	["f"] = "\f",
	["n"] = "\n",
	["r"] = "\r",
	["t"] = "\t",
	["v"] = "\v",
	["\\"] = "\\",
	["\""] = "\"",
	["'"] = "'",
	["`"] = "`",
	["\n"] = "\n",
}

local Symbols = {
	["{"] = true,
	["}"] = true,
	["["] = true,
	["]"] = true,
	["("] = true,
	[")"] = true,
	["="] = true,
	[","] = true,
	[";"] = true,
}

-- Returns the decoded string starting at the quote at Start and the index after its closing quote,
-- or nil when it is unterminated, has an invalid escape, or is an interpolated string.
local function ReadQuoted(Source: string, Start: number): (string?, number)
	local Quote = string.sub(Source, Start, Start)
	local Parts: {string} = {}
	local Index = Start + 1

	while Index <= #Source do
		local Character = string.sub(Source, Index, Index)

		if Character == Quote then
			return table.concat(Parts), Index + 1
		elseif Character == "\n" or (Quote == "`" and Character == "{") then
			return nil, Index
		elseif Character ~= "\\" then
			Parts[#Parts + 1] = Character
			Index += 1
			continue
		end

		local Escape = string.sub(Source, Index + 1, Index + 1)
		local Simple = SimpleEscapes[Escape]
		local Digits = string.match(Source, "^%d%d?%d?", Index + 1)
		local Hex = string.match(Source, "^x(%x%x)", Index + 1)
		local Code = string.match(Source, "^u{(%x+)}", Index + 1)

		if Simple then
			Parts[#Parts + 1] = Simple
			Index += 2
		elseif Escape == "z" then
			Index = string.find(Source, "%S", Index + 2) or #Source + 1
		elseif Digits then
			local Byte = tonumber(Digits) :: number

			if Byte > 255 then
				return nil, Index
			end

			Parts[#Parts + 1] = string.char(Byte)
			Index += 1 + #Digits
		elseif Hex then
			Parts[#Parts + 1] = string.char(tonumber(Hex, 16) :: number)
			Index += 4
		elseif Code then
			local CodePoint = tonumber(Code, 16) :: number

			if CodePoint > 0x10FFFF then
				return nil, Index
			end

			Parts[#Parts + 1] = utf8.char(CodePoint)
			Index += 4 + #Code
		else
			return nil, Index
		end
	end

	return nil, Index
end

local function Tokenize(Source: string): {Token}?
	local Tokens: {Token} = {}
	local Index = 1

	while Index <= #Source do
		local Character = string.sub(Source, Index, Index)

		if string.find(Character, "%s") then
			Index += 1
		elseif string.sub(Source, Index, Index + 1) == "--" then
			local Equals = string.match(Source, "^%[(=*)%[", Index + 2)

			if Equals then
				local CloseEnd = select(2, string.find(Source, `]{Equals}]`, Index + #Equals + 4, true))

				if not CloseEnd then
					return nil
				end

				Index = CloseEnd + 1
			else
				Index = (string.find(Source, "\n", Index, true) or #Source) + 1
			end
		elseif Character == "\"" or Character == "'" or Character == "`" then
			local Value, Next = ReadQuoted(Source, Index)

			if not Value then
				return nil
			end

			Tokens[#Tokens + 1] = {Kind = "String", Text = Value}
			Index = Next
		else
			local Equals = string.match(Source, "^%[(=*)%[", Index)
			local Name = string.match(Source, "^[%a_][%w_]*", Index)

			if Equals then
				local ContentStart = Index + #Equals + 2
				local CloseStart, CloseEnd = string.find(Source, `]{Equals}]`, ContentStart, true)

				if not CloseStart or not CloseEnd then
					return nil
				end

				local Content = string.sub(Source, ContentStart, CloseStart - 1)
				local Value = string.match(Content, "^\r?\n(.*)$") or Content

				Tokens[#Tokens + 1] = {Kind = "String", Text = Value}
				Index = CloseEnd + 1
			elseif Name then
				Tokens[#Tokens + 1] = {Kind = "Name", Text = Name}
				Index += #Name
			else
				Tokens[#Tokens + 1] = {Kind = if Symbols[Character] then "Symbol" else "Other", Text = Character}
				Index += 1
			end
		end
	end

	return Tokens
end

local function IsSymbol(Token: Token?, Text: string): boolean
	return Token ~= nil and Token.Kind == "Symbol" and Token.Text == Text
end

local function IsFieldEnd(Token: Token?): boolean
	return IsSymbol(Token, ",") or IsSymbol(Token, ";") or IsSymbol(Token, "}")
end

-- Moves to the "," or ";" ending the current field, or the "}" closing its table, across nested brackets.
local function SkipField(Parser: Parser)
	local Depth = 0

	while true do
		local Token = Parser.Tokens[Parser.Position]

		if not Token then
			break
		end

		if Depth == 0 and IsFieldEnd(Token) then
			return
		elseif IsSymbol(Token, "{") or IsSymbol(Token, "[") or IsSymbol(Token, "(") then
			Depth += 1
		elseif IsSymbol(Token, "}") or IsSymbol(Token, "]") or IsSymbol(Token, ")") then
			Depth -= 1
		end

		Parser.Position += 1
	end
end

-- Reads a value up to the end of its field: a string, a table constructor, or false for anything else, which is skipped.
-- Fields with a non-string key and positional values are read for their extent only.
local function ParseValue(Parser: Parser): ConfigValue
	local Tokens = Parser.Tokens
	local First = Tokens[Parser.Position]
	local Value: ConfigValue = false

	if First and First.Kind == "String" then
		Value = First.Text
		Parser.Position += 1
	elseif IsSymbol(First, "{") then
		local Fields: ConfigTable = {}
		local Closed = false

		Parser.Position += 1

		while true do
			local Token = Tokens[Parser.Position]

			if not Token then
				break
			end

			if IsSymbol(Token, "}") then
				Closed = true
				Parser.Position += 1
				break
			end

			local KeyToken = Tokens[Parser.Position + 1]

			if Token.Kind == "Name" and IsSymbol(KeyToken, "=") then
				Parser.Position += 2
				Fields[#Fields + 1] = {Key = Token.Text, Value = ParseValue(Parser)}
			elseif IsSymbol(Token, "[") and KeyToken and KeyToken.Kind == "String" and IsSymbol(Tokens[Parser.Position + 2], "]") and IsSymbol(Tokens[Parser.Position + 3], "=") then
				Parser.Position += 4
				Fields[#Fields + 1] = {Key = KeyToken.Text, Value = ParseValue(Parser)}
			elseif IsSymbol(Token, "[") then
				SkipField(Parser)
			elseif not IsFieldEnd(Token) then
				ParseValue(Parser)
			end

			if IsSymbol(Tokens[Parser.Position], ",") or IsSymbol(Tokens[Parser.Position], ";") then
				Parser.Position += 1
			end
		end

		if not Closed then
			Parser.Failed = true
		end

		Value = Fields
	end

	local Next = Tokens[Parser.Position]

	if not Next or IsFieldEnd(Next) then
		return Value
	end

	SkipField(Parser)

	return false
end

--[=[
	Returns the fields of the table `Source` returns, or nil when it is not a literal `return {...}`.
]=]
local function Parse(Source: string): ConfigTable?
	local Tokens = Tokenize(Source)

	if not Tokens or not (Tokens[1] and Tokens[1].Kind == "Name" and Tokens[1].Text == "return") or not IsSymbol(Tokens[2], "{") then
		return nil
	end

	local Parser = {Tokens = Tokens, Position = 2, Failed = false}
	local Fields = ParseValue(Parser)

	return if Parser.Failed or type(Fields) ~= "table" then nil else Fields
end

--[=[
	Returns the value of the last field named `Key`, or nil when `Table` is not a table or has no such field.
]=]
local function ReadField(Table: ConfigValue?, Key: string): ConfigValue?
	if type(Table) ~= "table" then
		return nil
	end

	for Index = #Table, 1, -1 do
		if Table[Index].Key == Key then
			return Table[Index].Value
		end
	end

	return nil
end

return {
	Parse = Parse,
	ReadField = ReadField,
}
