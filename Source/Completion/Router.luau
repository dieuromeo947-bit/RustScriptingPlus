--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Maps a provider kind to its provider function, withholding providers whose project index is stale.
]]

local ProvidersReferences = require("./Providers/References")
local ProvidersDefinitions = require("./Providers/Definitions")
local ProvidersServices = require("./Providers/Services")
local ProvidersModules = require("./Providers/Modules")
local ProvidersStatic = require("./Providers/Static")

local CompletionContext = require("./Context")
local CompletionSession = require("./Session")

local ProjectIndex = require("@Project/Index")

type Provider = (CompletionSession.Session) -> ()

local Providers = {
	Static = ProvidersStatic,
	Service = ProvidersServices,
	Module = ProvidersModules,
	Reference = ProvidersReferences,
	Definition = ProvidersDefinitions,
}

local DirtyGroups = {
	Definition = "Definitions",
	Module = "Modules",
	Reference = "References",
}

local function GetProvider(Project: ProjectIndex.Index, Kind: CompletionContext.ProviderKind): Provider?
	local Group = DirtyGroups[Kind]

	if Group and Project:IsGroupDirty(Group) then
		return nil
	end

	return Providers[Kind]
end

return GetProvider
