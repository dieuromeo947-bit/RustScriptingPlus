--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Maps a changed setting or list key to the invalidation tags its schema declares.
        Consumers use the tags to rebuild only the caches the setting affects.
]]

local Schema = require("./Schema")

local Empty = {
	Tags = {},
}

type Tag = Schema.InvalidationTag

export type Result = {
	Tags: {[Tag]: boolean},
}

local function FromTags(List: {Tag}): Result
	local Tags: {[Tag]: boolean} = {}

	for _, Tag in List do
		Tags[Tag] = true
	end

	return {
		Tags = Tags,
	}
end

local function FromSettingKey(Key: string): Result
	local Entry = Schema.Get(Key)

	return if Entry then FromTags(Entry.Invalidates) else Empty
end

local function FromListKey(Key: Schema.ListKey): Result
	return FromTags(Schema.ListInvalidates[Key])
end

return {
	Empty = Empty,
	FromListKey = FromListKey,
	FromSettingKey = FromSettingKey,
}
