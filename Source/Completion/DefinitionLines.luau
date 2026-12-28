--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Writes the declarations a catalog definition needs: the services and other definitions it
        reads (each declared once, before its readers) and the definition itself.

    Invariants:
        - A definition already bound at the usage line, by name or by an import of the same instance, is reused, never declared again.
        - Every reference to a definition inside an expression uses the local name that definition ends up with.
        - A service whose name is taken by another binding is reached inline.
]]

local ImportDeclarations = require("./ImportDeclarations")
local ImportSource = require("./ImportSource")

local Identifiers = require("@Shared/Identifiers")
local SettingsDefinitions = require("@Settings/Definitions")

type Site = ImportDeclarations.Site
type Definition = SettingsDefinitions.Definition

type State = {
	Site: Site,
	Visited: {[string]: boolean},
	IdentityToName: {[string]: string},
	Lines: {string},
}

-- Rewrites each definition name (and alias) in an expression to the local name its definition was given.
local function RewriteDefinitionNames(State: State, Expression: string): string
	local Replacements: {[string]: string} = {}
	local ByIdentity = State.Site.Settings.Definitions.ByIdentity

	for Identity, LocalName in State.IdentityToName do
		local Group = ByIdentity[Identity]

		if Group then
			for _, Definition in Group do
				if LocalName == Definition.Name then
					continue
				end

				Replacements[Definition.Name] = LocalName

				for _, Alias in Definition.Aliases do
					Replacements[Alias] = LocalName
				end
			end
		end
	end

	return if next(Replacements) == nil then Expression else Identifiers.Replace(Expression, Replacements)
end

-- The name or alias of a definition that is already bound at the usage line, in its own or the configured case.
local function FindVisibleDefinitionName(Site: Site, Name: string): string?
	if ImportDeclarations.HasVisibleBinding(Site, Name) then
		return Name
	end

	local CasedName = ImportDeclarations.ReadCasedAlias(Site.Settings, "DefinitionCase", Name)

	if CasedName ~= Name and ImportDeclarations.HasVisibleBinding(Site, CasedName) then
		return CasedName
	end

	return nil
end

local function FindVisibleDefinitionAlias(Site: Site, Name: string): string?
	local Visible = FindVisibleDefinitionName(Site, Name)

	if Visible then
		return Visible
	end

	local Definition = Site.Settings.Definitions.ByName[Name]

	if Definition then
		for _, Alias in Definition.Aliases do
			local AliasVisible = FindVisibleDefinitionName(Site, Alias)

			if AliasVisible then
				return AliasVisible
			end
		end
	end

	return nil
end

-- The definition's expression with every import written out from its service, as an instance path is matched by.
local function ReadDefinitionSource(Site: Site, Name: string): string?
	local Definition = Site.Settings.Definitions.ByName[Name]

	if not Definition then
		return nil
	end

	local Sources: {[string]: string} = {}

	for Index, Dependency in Definition.Imports do
		local Source = if Dependency.Kind == "Service"
			then ImportSource.BuildServiceExpression(Site.Options, Dependency.Name)
			else ReadDefinitionSource(Site, Dependency.Name)

		if Source then
			Sources[tostring(Index)] = Source
		end
	end

	return (string.gsub(Definition.Expression, "<%$(%d+)>", Sources))
end

-- The local name a definition is already bound to at the usage line: its own name or alias, or an import of the same instance.
local function FindExistingDefinition(Site: Site, Name: string): string?
	local Visible = FindVisibleDefinitionAlias(Site, Name)

	if Visible then
		return Visible
	end

	local Source = ReadDefinitionSource(Site, Name)

	return if Source then ImportDeclarations.FindVisibleReferenceAlias(Site, Source) else nil
end

local function ReadDependencyName(State: State, Dependency: SettingsDefinitions.Import): string
	local Site = State.Site

	if Dependency.Kind == "Service" then
		return State.IdentityToName[`Service:{Dependency.Name}`] or (ImportDeclarations.BuildServiceImport(Site, Dependency.Name))
	end

	local Definition = Site.Settings.Definitions.ByName[Dependency.Name]
	local Identity = if Definition then Definition.Identity else Dependency.Name

	return State.IdentityToName[Identity]
		or FindExistingDefinition(Site, Dependency.Name)
		or ImportDeclarations.ReadCasedAlias(Site.Settings, "DefinitionCase", Dependency.Name)
end

local function RenderExpression(State: State, Definition: Definition): string
	if not string.find(Definition.Expression, "<$", 1, true) then
		return RewriteDefinitionNames(State, Definition.Expression)
	end

	local Names: {[string]: string} = {}

	for Index, Dependency in Definition.Imports do
		Names[tostring(Index)] = ReadDependencyName(State, Dependency)
	end

	return (string.gsub(Definition.Expression, "<%$(%d+)>", Names))
end

-- Declares a definition after the services and definitions it reads, each at most once.
local function AddLines(State: State, Name: string, LocalName: string)
	if State.Visited[Name] then
		return
	end

	State.Visited[Name] = true

	local Site = State.Site
	local Definition = Site.Settings.Definitions.ByName[Name]

	if not Definition then
		return
	end

	local IdentityToName = State.IdentityToName
	local Lines = State.Lines

	for _, Dependency in Definition.Imports do
		if Dependency.Kind == "Service" then
			local ServiceIdentity = `Service:{Dependency.Name}`

			if not IdentityToName[ServiceIdentity] then
				local Alias, Declaration = ImportDeclarations.BuildServiceImport(Site, Dependency.Name)

				IdentityToName[ServiceIdentity] = Alias

				if Declaration then
					Lines[#Lines + 1] = Declaration
				end
			end
		else
			local DependencyDefinition = Site.Settings.Definitions.ByName[Dependency.Name]

			if DependencyDefinition then
				local Identity = DependencyDefinition.Identity

				if IdentityToName[Identity] then
					continue
				else
					local ExistingName = FindExistingDefinition(Site, Dependency.Name)

					if ExistingName then
						IdentityToName[Identity] = ExistingName
					else
						AddLines(State, Dependency.Name, ImportDeclarations.ReadCasedAlias(Site.Settings, "DefinitionCase", Dependency.Name))
					end
				end
			end
		end
	end

	IdentityToName[Definition.Identity] = LocalName
	Lines[#Lines + 1] = ImportDeclarations.BuildDeclaration(Site.Settings, "Definition", LocalName, RenderExpression(State, Definition), Definition.Kind)
end

-- The declaration lines that bind the named definition and the name it is bound to: an existing binding
-- (with no lines) when there is one, else LocalName.
local function Build(Site: Site, Name: string, LocalName: string): ({string}, string)
	local ExistingName = FindExistingDefinition(Site, Name)

	if ExistingName then
		return {}, ExistingName
	end

	local State = {
		Site = Site,
		Visited = {},
		IdentityToName = {},
		Lines = {},
	}

	AddLines(State, Name, LocalName)

	return State.Lines, LocalName
end

return Build
