--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Checks a draft definition against the whole draft list and previews the lines a completion of it inserts.
        Errors (empty expression, missing or renamed imports, circular imports) block the preview; cautions (unused
        imports, names read but not imported, others still importing an old name) are shown but the definition works.
        A problem may carry a one-click fix.

    Design Notes:
        The preview writes declarations with the completion engine's own rules (const, type annotation and assertion,
        service and definition casing, custom service aliases, quote style), so it matches what autocomplete inserts.
        Renames maps a definition's old name to the draft renamed away from it; it lives while the page is mounted.
]]

local CompletionContext = require("@Completion/Context")
local Dictionary = require("@Shared/Dictionary")
local Identifiers = require("@Shared/Identifiers")
local ImportDeclarations = require("@Completion/ImportDeclarations")
local ImportSource = require("@Completion/ImportSource")
local SettingsDefinitions = require("@Settings/Definitions")
local SettingsStore = require("@Settings/Store")

type Draft = SettingsDefinitions.Draft

export type Fix = {
	Label: string,
	Run: () -> (),
}

export type Problem = {
	Text: string,
	Fix: Fix?,
}

export type Result = {
	Errors: {Problem},
	Cautions: {Problem},
	-- The inserted lines; nil while there are errors.
	Lines: {string}?,
}

export type Renames = {[string]: Draft}

local function Find(Drafts: {Draft}, Name: string): Draft?
	for _, Draft in Drafts do
		if Draft.Name == Name then
			return Draft
		end
	end

	return nil
end

local function Imported(Draft: Draft, Name: string): SettingsDefinitions.Import?
	for _, Import in Draft.Imports do
		if Import.Name == Name then
			return Import
		end
	end

	return nil
end

-- The draft that was renamed away from Name, while nothing else has taken Name.
local function Successor(Drafts: {Draft}, Renames: Renames, Name: string): Draft?
	local Renamed = Renames[Name]

	return if Renamed and not Find(Drafts, Name) and table.find(Drafts, Renamed) then Renamed else nil
end

-- Drafts importing the definition Name.
local function Dependents(Drafts: {Draft}, Name: string): {Draft}
	local Found: {Draft} = {}

	for _, Draft in Drafts do
		for _, Import in Draft.Imports do
			if Import.Kind == "Definition" and Import.Name == Name then
				table.insert(Found, Draft)

				break
			end
		end
	end

	return Found
end

-- Points Draft's import of Old at New, renaming Old where the expression reads it.
local function Retarget(Draft: Draft, Old: string, New: string)
	local Import = Imported(Draft, Old)

	if Import then
		Import.Name = New
	end

	Draft.Expression = Identifiers.Replace(Draft.Expression, {[Old] = New})
end

-- Everything a completion of Root declares: the services and drafts it reads (transitively, each before its readers)
-- and Root itself; or the cycle when there is one.
local function Collect(Drafts: {Draft}, Root: Draft): ({string}, {Draft}, {string}?)
	local Services: {string} = {}
	local Done: {Draft} = {}
	local Visiting: {string} = {}

	local function Visit(Draft: Draft): {string}?
		if table.find(Done, Draft) then
			return nil
		end

		local Start = table.find(Visiting, Draft.Name)

		if Start then
			local Cycle = table.move(Visiting, Start, #Visiting, 1, {})

			table.insert(Cycle, Draft.Name)

			return Cycle
		end

		table.insert(Visiting, Draft.Name)

		for _, Import in Draft.Imports do
			if Import.Kind == "Service" then
				if not table.find(Services, Import.Name) then
					table.insert(Services, Import.Name)
				end
			else
				local Dependency = Find(Drafts, Import.Name)

				if Dependency then
					local Cycle = Visit(Dependency)

					if Cycle then
						return Cycle
					end
				end
			end
		end

		table.remove(Visiting)
		table.insert(Done, Draft)

		return nil
	end

	local Cycle = Visit(Root)

	return Services, Done, Cycle
end

-- The draft's expression with each import read through the local name the completion gives it.
local function Render(Settings: SettingsStore.Store, Draft: Draft): string
	local function Visit(Word: string): string?
		local Import = Imported(Draft, Word)

		if not Import then
			return nil
		elseif Import.Kind == "Service" then
			return ImportDeclarations.ReadServiceLocalName(Settings, Word) or "workspace"
		end

		return ImportDeclarations.ReadCasedAlias(Settings, "DefinitionCase", Word)
	end

	return Identifiers.Map(Draft.Expression, Visit)
end

-- The generated import block: services, a blank line, then definitions in list order with a blank line above each
-- spaced one.
local function Layout(Settings: SettingsStore.Store, Drafts: {Draft}, Services: {string}, Done: {Draft}): {string}
	local Options = CompletionContext.BuildSourceOptions(Settings, "Server")
	local Lines: {string} = {}
	local Positions: {[Draft]: number} = {}
	local Position = 0

	for _, Draft in Drafts do
		Position += if Draft.Spaced then 2 else 1
		Positions[Draft] = Position
	end

	table.sort(Services)

	for _, Service in Services do
		local LocalName = ImportDeclarations.ReadServiceLocalName(Settings, Service)

		if LocalName then
			table.insert(
				Lines,
				ImportDeclarations.BuildDeclaration(Settings, "Service", LocalName, ImportSource.BuildServiceExpression(Options, Service), Service)
			)
		end
	end

	local Sorted = table.clone(Done)

	table.sort(Sorted, function(Left: Draft, Right: Draft): boolean
		return Positions[Left] < Positions[Right]
	end)

	for Index, Draft in Sorted do
		local Previous = Sorted[Index - 1]
		local Separated = if Previous then Positions[Draft] ~= Positions[Previous] + 1 else #Lines > 0

		if Separated then
			table.insert(Lines, "")
		end

		table.insert(
			Lines,
			ImportDeclarations.BuildDeclaration(
				Settings,
				"Definition",
				ImportDeclarations.ReadCasedAlias(Settings, "DefinitionCase", Draft.Name),
				Render(Settings, Draft),
				if Draft.Kind ~= "" then Draft.Kind else nil
			)
		)
	end

	return Lines
end

local function Analyze(Settings: SettingsStore.Store, Drafts: {Draft}, Draft: Draft, Renames: Renames): Result
	local Errors: {Problem} = {}
	local Cautions: {Problem} = {}
	local Used = Identifiers.Roots(Draft.Expression)

	if Draft.Expression == "" then
		table.insert(Errors, {Text = "The expression is empty."})
	end

	for _, Import in Draft.Imports do
		local Renamed = if Import.Kind == "Definition" then Successor(Drafts, Renames, Import.Name) else nil

		if Renamed then
			local Old = Import.Name
			local New = Renamed.Name

			local function UseNew()
				Retarget(Draft, Old, New)
			end

			table.insert(Errors, {Text = `Imports {Old}, which was renamed to {New}.`, Fix = {Label = `Use {New}`, Run = UseNew}})
		elseif Import.Kind == "Definition" and not Find(Drafts, Import.Name) then
			table.insert(Errors, {Text = `Imports {Import.Name}, which no longer exists. Replace the import.`})
		elseif Draft.Expression ~= "" and not Used[Import.Name] then
			table.insert(Cautions, {Text = `{Import.Name} is imported but not used in the expression.`})
		end
	end

	local UsedNames: {string} = {}

	for Name in Used do
		table.insert(UsedNames, Name)
	end

	table.sort(UsedNames)

	for _, Name in UsedNames do
		local IsDefinition = Find(Drafts, Name) ~= nil

		if not Imported(Draft, Name) and Name ~= Draft.Name and (IsDefinition or Dictionary.Services[Name] ~= nil) then
			local function AddImport()
				table.insert(Draft.Imports, {Kind = if IsDefinition then "Definition" else "Service", Name = Name} :: SettingsDefinitions.Import)
			end

			table.insert(Cautions, {Text = `{Name} is used but not imported.`, Fix = {Label = "Import", Run = AddImport}})
		end
	end

	-- Old names of this definition that others still import.
	for Old, Renamed in Renames do
		local Stale = if Renamed == Draft and Successor(Drafts, Renames, Old) == Draft then Dependents(Drafts, Old) else {}

		if #Stale > 0 then
			local Names: {string} = {}

			for _, Other in Stale do
				table.insert(Names, Other.Name)
			end

			local function UpdateAll()
				for _, Other in Stale do
					Retarget(Other, Old, Draft.Name)
				end
			end

			table.insert(Cautions, {
				Text = `{table.concat(Names, ", ")} still {if #Stale == 1 then "imports" else "import"} the old name {Old}.`,
				Fix = {Label = if #Stale == 1 then "Update it" else `Update {#Stale}`, Run = UpdateAll},
			})
		end
	end

	if #Errors == 0 then
		local Services, Done, Cycle = Collect(Drafts, Draft)

		if Cycle then
			table.insert(Errors, {Text = `Circular imports: {table.concat(Cycle, " → ")}.`})
		else
			return {Errors = Errors, Cautions = Cautions, Lines = Layout(Settings, Drafts, Services, Done)}
		end
	end

	return {Errors = Errors, Cautions = Cautions, Lines = nil}
end

return {
	Analyze = Analyze,
	Find = Find,
	Imported = Imported,
}
