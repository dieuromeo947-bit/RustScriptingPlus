--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Reads typed setting values from a settings store.
        Falls back to defaults when a value is missing or has the wrong type.
]]

local SettingsStore = require("./Store")

local function GetString(Settings: SettingsStore.Store, Key: string, Default: string): string
	local Value = Settings:Get(Key)

	return if type(Value) == "string" and Value ~= "" then Value else Default
end

local function GetOptionalString(Settings: SettingsStore.Store, Key: string): string?
	local Value = Settings:Get(Key)

	return if type(Value) == "string" and Value ~= "" then Value else nil
end

local function GetBoolean(Settings: SettingsStore.Store, Key: string, Default: boolean): boolean
	local Value = Settings:Get(Key)

	return if type(Value) == "boolean" then Value else Default
end

return {
	GetString = GetString,
	GetOptionalString = GetOptionalString,
	GetBoolean = GetBoolean,
}
