--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        The Format toolbar button and the "Scripting+: Format" plugin action (which users can bind to a keyboard shortcut in
        Customize Shortcuts): both format the script open in the editor with the Formatter settings. The button's
        icon is Studio's own Format Document icon, in the variant for Studio's current theme.

    Side Effects:
        Replaces the open document's text in one editor edit; warns in the Output when no script is open or its code
        does not parse.

    Design Notes:
        The cursor goes back to its line and column, clamped to the formatted text: formatting moves code, so this
        keeps the view near where it was rather than following the exact token.
]]

local ScriptEditorService = game:GetService("ScriptEditorService")
local StudioService = game:GetService("StudioService")

local Formatter = require("@Formatter")
local SettingsStore = require("@Settings/Store")

local IconPath = "rbxasset://studio_svg_textures/Shared/Ribbon/%s/Medium/RibbonFormatDocument.png"

-- The icon for Studio's current theme.
local function ThemedIcon(): string
	return string.format(IconPath, if settings().Studio.Theme.Name == "Light" then "Light" else "Dark")
end

local function FormatOpenScript(Settings: SettingsStore.Store)
	local Script = StudioService.ActiveScript

	if not Script or not Script:IsA("LuaSourceContainer") then
		warn("Scripting+: open a script to format it.")
		return
	end

	local Found, Document = pcall(ScriptEditorService.FindScriptDocument, ScriptEditorService, Script)

	if not Found or not Document then
		warn("Scripting+: open a script to format it.")
		return
	end

	local Source = Document:GetText()
	local Formats, Result = pcall(Formatter.Format, Source, Formatter.Read(Settings))

	if not Formats then
		warn(`Scripting+ could not format {Script:GetFullName()}:\n{Result}`)
		return
	end

	if Result == Source then
		return
	end

	local CursorLine, CursorCharacter = Document:GetSelection()
	local LastLine = Document:GetLineCount()
	local Edited, Problem = pcall(Document.EditTextAsync, Document, Result, 1, 1, LastLine, #Document:GetLine(LastLine) + 1)

	if not Edited then
		warn(`Scripting+ could not format {Script:GetFullName()}: {Problem}`)
		return
	end

	local Line = math.min(CursorLine, Document:GetLineCount())
	local Character = math.min(CursorCharacter, #Document:GetLine(Line) + 1)

	pcall(Document.ForceSetSelectionAsync, Document, Line, Character, Line, Character)
end

-- Adds the button to Toolbar and the action to Plugin; returns what removes them.
local function Create(Plugin: Plugin, Toolbar: PluginToolbar, Settings: SettingsStore.Store): () -> ()
	local Button = Toolbar:CreateButton("Format", "Format the open script with the Formatter settings.", ThemedIcon())
	local Action = Plugin:CreatePluginAction("ScriptingPlusFormatScript", "Scripting+: Format", "Format the open script with the Formatter settings.", "", true)
	local Theme = settings().Studio.ThemeChanged:Connect(function()
		Button.Icon = ThemedIcon()
	end)

	Button.ClickableWhenViewportHidden = true
	Button.Click:Connect(function()
		Button:SetActive(false)
		FormatOpenScript(Settings)
	end)
	Action.Triggered:Connect(function()
		FormatOpenScript(Settings)
	end)

	return function()
		Theme:Disconnect()
		Action:Destroy()
		Button:Destroy()
	end
end

return Create
