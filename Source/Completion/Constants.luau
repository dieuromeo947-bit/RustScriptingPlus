--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Centralizes the autocomplete callback identity, its priority, and the plugin item limits.

    Design Notes:
        SameNameLimit bounds the extra items one request offers for names already in the list: they insert the same
        text, so each one's import edit is built during the request instead of after acceptance.
]]

return {
	CallbackName = "ScriptingPlus",
	CallbackPriority = 3,
	ItemLimit = 3000,
	SameNameLimit = 8,
}
