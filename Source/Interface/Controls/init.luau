--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Collects every control's style rules, in one list for the widget's style sheet. Pages require the controls
        they use directly.
]]

local Button = require("@self/Button")
local Checkbox = require("@self/Checkbox")
local CodeEditor = require("@self/CodeEditor")
local Collapse = require("@self/Collapse")
local DeleteButton = require("@self/DeleteButton")
local Empty = require("@self/Empty")
local EntryCard = require("@self/EntryCard")
local IconButton = require("@self/IconButton")
local Menu = require("@self/Menu")
local Modal = require("@self/Modal")
local Picker = require("@self/Picker")
local Scroll = require("@self/Scroll")
local Section = require("@self/Section")
local Segmented = require("@self/Segmented")
local Style = require("@Interface/Style")
local Toggle = require("@self/Toggle")
local Tooltip = require("@self/Tooltip")
local ValidatedInput = require("@self/ValidatedInput")
local ValueRow = require("@self/ValueRow")

local Rules: {Style.Rule} = {}

-- Base controls first: a control's rules may restyle the controls it contains (Picker, EntryCard).
for _, Group in {
	Button.Rules,
	IconButton.Rules,
	DeleteButton.Rules,
	Toggle.Rules,
	Checkbox.Rules,
	Segmented.Rules,
	ValidatedInput.Rules,
	ValueRow.Rules,
	Collapse.Rules,
	Section.Rules,
	EntryCard.Rules,
	Scroll.Rules,
	Empty.Rules,
	Tooltip.Rules,
	Menu.Rules,
	Modal.Rules,
	Picker.Rules,
	CodeEditor.Rules,
} do
	table.move(Group, 1, #Group, #Rules + 1, Rules)
end

return Rules
