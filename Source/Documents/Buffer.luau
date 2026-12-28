--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Owns source lines, character counts, size limits, and application of editor changes.
        Does not interpret Luau syntax or update project candidates.

    Invariants:
        - Character counts match the current line contents after every applied change.
]]

local Limits = require("./Limits")

export type Position = {
	line: number,
	character: number,
}

export type Range = {
	start: Position,
	["end"]: Position,
}

export type Change = {
	range: Range,
	text: string,
}

export type Changes = {Change}

export type Text = {
	Lines: {string},
	CharacterCount: number,
	Size: Limits.Size,
	ApplyChange: (Text, Change) -> (),
	Fork: (Text) -> Text,
}

local NewLine = "\n"

local function CountRemovedCharacters(Lines: {string}, Change: Change): number
	local StartPosition = Change.range.start
	local EndPosition = Change.range["end"]
	local StartLine = StartPosition.line
	local EndLine = EndPosition.line

	if StartLine == EndLine then
		return EndPosition.character - StartPosition.character
	end

	local Count = #(Lines[StartLine] or "") - StartPosition.character + 1

	Count += EndPosition.character - 1
	Count += EndLine - StartLine

	for Line = StartLine + 1, EndLine - 1 do
		Count += #(Lines[Line] or "")
	end

	return Count
end

local function ApplyChange(self: Text, Change: Change)
	local StartPosition = Change.range.start
	local EndPosition = Change.range["end"]
	local CurrentLines = self.Lines
	local StartLine = StartPosition.line
	local EndLine = EndPosition.line
	local RemovedCharacters = CountRemovedCharacters(CurrentLines, Change)
	local Prefix = string.sub(CurrentLines[StartLine] or "", 1, StartPosition.character - 1)
	local Suffix = string.sub(CurrentLines[EndLine] or "", EndPosition.character)

	self.CharacterCount += #Change.text - RemovedCharacters

	if StartLine == EndLine and not string.find(Change.text, NewLine, 1, true) then
		CurrentLines[StartLine] = `{Prefix}{Change.text}{Suffix}`

		return
	end

	local InsertLines = string.split(Change.text, NewLine)
	local InsertCount = #InsertLines
	local LineCount = #CurrentLines
	local NextLineCount = StartLine - 1 + InsertCount + math.max(0, LineCount - EndLine)

	-- The lines after the change move in place to follow the inserted ones; a shrinking text drops its last slots.
	if InsertCount ~= EndLine - StartLine + 1 then
		table.move(CurrentLines, EndLine + 1, LineCount, StartLine + InsertCount, CurrentLines)

		for Line = LineCount, NextLineCount + 1, -1 do
			CurrentLines[Line] = nil
		end
	end

	if InsertCount == 1 then
		CurrentLines[StartLine] = `{Prefix}{InsertLines[1]}{Suffix}`
	else
		CurrentLines[StartLine] = `{Prefix}{InsertLines[1]}`
		table.move(InsertLines, 2, InsertCount - 1, StartLine + 1, CurrentLines)
		CurrentLines[StartLine + InsertCount - 1] = `{InsertLines[InsertCount]}{Suffix}`
	end
end

-- An independent copy that changes apply to without touching this text.
local function Fork(self: Text): Text
	local Copy = table.clone(self)

	Copy.Lines = table.clone(self.Lines)

	return Copy
end

local function FromText(Text: string, Policy: Limits.Policy?): Text
	local Lines = string.split(Text, NewLine)

	return {
		Lines = Lines,
		CharacterCount = #Text,
		Size = Limits.Measure(Lines, #Text, Policy),
		ApplyChange = ApplyChange,
		Fork = Fork,
	}
end

return FromText
