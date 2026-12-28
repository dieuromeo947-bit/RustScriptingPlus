--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Defines the document size policy and decides whether a document is oversized.
        Oversized documents keep their text but are excluded from structure indexing.
]]

local SettingsStore = require("@Settings/Store")
local Schema = require("@Settings/Schema")

export type Size = {
	Characters: number,
	Lines: number,
	Oversized: boolean,
}

export type Policy = {
	MaxCharacters: number,
	MaxLines: number,
}

-- The settings schema owns the default limits.
local function ReadDefault(Key: string): number
	local Entry = Schema.Get(Key)
	local Default = if Entry then Entry.Default else nil

	if type(Default) ~= "number" then
		error(`Setting {Key} needs a number default`)
	end

	return Default
end

local DefaultPolicy = {
	MaxCharacters = ReadDefault("MaxDocumentCharacters"),
	MaxLines = ReadDefault("MaxDocumentLines"),
}

local function ReadNumber(Value: Schema.Value, Fallback: number): number
	return if type(Value) == "number" and math.isfinite(Value) and Value >= 0 then Value else Fallback
end

local function ReadPolicy(Settings: SettingsStore.Store): Policy
	return {
		MaxCharacters = ReadNumber(Settings:Get("MaxDocumentCharacters"), DefaultPolicy.MaxCharacters),
		MaxLines = ReadNumber(Settings:Get("MaxDocumentLines"), DefaultPolicy.MaxLines),
	}
end

local function Measure(Lines: {string}, Characters: number, Policy: Policy?): Size
	local ActivePolicy = Policy or DefaultPolicy

	return {
		Characters = Characters,
		Lines = #Lines,
		Oversized = Characters > ActivePolicy.MaxCharacters or #Lines > ActivePolicy.MaxLines,
	}
end

return {
	Measure = Measure,
	ReadPolicy = ReadPolicy,
}
