--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        The one namespace of names autocomplete offers from user entries: definitions (and their aliases), custom
        service aliases and snippets. A name may be used once across them (case-insensitively) and may not be a Roblox
        service name other than the entry's own service.

    Design Notes:
        Entries are told apart by owner keys ("Definition:Player", "Service:ReplicatedStorage", "Snippet:Hello") made
        from what the store holds, so an entry being edited can keep its own name.
]]

local Dictionary = require("@Shared/Dictionary")
local NamePolicy = require("@Shared/NamePolicy")
local SettingsStore = require("./Store")

-- Lowercased Roblox service names.
local ServiceNames: {[string]: boolean} = {}

for Service in Dictionary.Services do
	ServiceNames[string.lower(Service)] = true
end

local function DefinitionKey(Name: string): string
	return `Definition:{Name}`
end

local function ServiceKey(Service: string): string
	return `Service:{Service}`
end

local function SnippetKey(Name: string): string
	return `Snippet:{Name}`
end

-- The label of the first entry other than the one with key Self that uses the lowercased name Lower.
local function FindOwner(Settings: SettingsStore.Store, Lower: string, Self: string?): string?
	for _, Definition in Settings.Definitions.List do
		if string.lower(Definition.Name) == Lower and DefinitionKey(Definition.Name) ~= Self then
			return `the definition {Definition.Name}`
		end

		for _, Alias in Definition.Aliases do
			if string.lower(Alias) == Lower and DefinitionKey(Definition.Name) ~= Self then
				return `an alias of {Definition.Name}`
			end
		end
	end

	for _, Entry in Settings.CustomServices do
		if string.lower(Entry.Alias) == Lower and ServiceKey(Entry.Service) ~= Self then
			return `the service {Entry.Service}`
		end
	end

	for _, Snippet in Settings.Snippets do
		if string.lower(Snippet.Name) == Lower and SnippetKey(Snippet.Name) ~= Self then
			return `the snippet {Snippet.Name}`
		end
	end

	return nil
end

-- Why Text cannot name the entry with key Self ("" when it can). Allowed is a Roblox service name the entry may use
-- (a custom service's own name).
local function Problem(Settings: SettingsStore.Store, Text: string, Self: string, Allowed: string?): string
	local Name = string.match(Text, "^%s*(.-)%s*$") or ""
	local Lower = string.lower(Name)

	if Name == "" then
		return "Enter a name."
	elseif not NamePolicy.IsIdentifier(Name) then
		return "Use letters, digits and _, not starting with a digit."
	end

	local Owner = FindOwner(Settings, Lower, Self)

	if Owner then
		return `Already used by {Owner}.`
	elseif ServiceNames[Lower] and Lower ~= string.lower(Allowed or "") then
		return `{Name} is a Roblox service name.`
	end

	return ""
end

-- Whether an entry uses Name (case-insensitively).
local function IsOwned(Settings: SettingsStore.Store, Name: string): boolean
	return FindOwner(Settings, string.lower(Name), nil) ~= nil
end

-- First name nothing uses: Base, Base2, Base3, ...
local function Unique(Settings: SettingsStore.Store, Base: string): string
	local Index = 1

	while true do
		local Name = if Index == 1 then Base else `{Base}{Index}`

		if not IsOwned(Settings, Name) and not ServiceNames[string.lower(Name)] then
			return Name
		end

		Index += 1
	end
end

return {
	DefinitionKey = DefinitionKey,
	IsOwned = IsOwned,
	Problem = Problem,
	ServiceKey = ServiceKey,
	SnippetKey = SnippetKey,
	Unique = Unique,
}
