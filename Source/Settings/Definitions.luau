--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Owns the definition list autocomplete offers (Camera, Player, Character, ...): normalizes the persisted list,
        seeds it from the built-in definitions while none is saved, writes it back, and indexes it by name, alias and
        identity for the completion engine and document structure.

    Invariants:
        - Names and aliases are identifiers, used once across the whole list (case-insensitively).
        - The list is in Order; a gap in the numbering stands for a blank line between generated imports.
        - An expression reads its imports through <$N> placeholders, N being the import's position.
        - A definition with an empty expression is still being written: it is kept but autocomplete ignores it.
        - So is a definition on an import cycle (it imports itself through other definitions), as reading its source
          would never end. The definitions page reports the cycle; a hand-edited save may contain one too.

    Design Notes:
        The definitions page edits drafts instead: expressions name their imports, and Spaced (a blank line above the
        definition) stands in for gaps in the Order numbering. ToDrafts and FromDrafts convert between the two.
        The built-in definitions are read once, at load; BuiltinDraft hands out copies because callers edit drafts.
]]

local Dictionary = require("@Shared/Dictionary")
local Identifiers = require("@Shared/Identifiers")
local NamePolicy = require("@Shared/NamePolicy")
local Schema = require("./Schema")

export type Import = Dictionary.DefinitionImport

export type Definition = {
	Name: string,
	Detail: string,
	Expression: string,
	Context: Dictionary.DefinitionContext,
	Kind: string?,
	-- What the definition stands for; definitions with one identity are the same instance under other names.
	Identity: string,
	Aliases: {string},
	Order: number,
	Imports: {Import},
	-- The built-in definition this entry started from, so it can be reset to it.
	Builtin: string?,
}

export type Catalog = {
	-- Every definition, unusable ones (empty expression, on an import cycle) included.
	List: {Definition},
	-- The definitions autocomplete uses, in order; the lookups below hold only these.
	Usable: {Definition},
	ByName: {[string]: Definition},
	-- Lowercased names and aliases.
	BySpelling: {[string]: Definition},
	-- Lowercased spellings of every name and alias in every case mode, as imports may be named.
	ByLocalName: {[string]: Definition},
	ByIdentity: {[string]: {Definition}},
}

export type Draft = {
	Name: string,
	Detail: string,
	-- Reads its imports by name.
	Expression: string,
	-- "" for none.
	Kind: string,
	Client: boolean,
	Server: boolean,
	Plugin: boolean,
	Imports: {Import},
	Aliases: {string},
	Builtin: string?,
	-- Set only when it differs from the name; otherwise the identity follows the name, as it does when saved.
	Identity: string?,
	-- A blank line above it in generated imports.
	Spaced: boolean,
}

type Record = {[string]: Schema.Variant}

local CaseModes = {"Automatic", "Pascal", "Camel", "Snake"} :: {NamePolicy.CaseMode}

-- The built-in definitions as a saved list would hold them. Read only reads these records, so they are shared.
local BuiltinRecords: {Record} = {}

for Name, Info in Dictionary.Definitions do
	local Imports: {Schema.Variant} = {}

	for _, Import in Info.Imports do
		table.insert(Imports, {Kind = Import.Kind, Name = Import.Name} :: Record)
	end

	table.insert(BuiltinRecords, {
		Name = Name,
		Detail = Info.Detail,
		Expression = Info.Expression,
		Kind = Info.Kind,
		Identity = Info.Identity,
		Client = Info.Context.Client,
		Server = Info.Context.Server,
		Plugin = Info.Context.Plugin,
		Aliases = (Info.Aliases or {}) :: {Schema.Variant},
		Order = Info.Order,
		Imports = Imports,
		Builtin = Name,
	} :: Record)
end

local function ReadString(Record: Record, Field: string): string?
	local Value = Record[Field]

	return if type(Value) == "string" and Value ~= "" then Value else nil
end

local function ReadImports(Value: Schema.Variant): {Import}
	local Imports: {Import} = {}

	if type(Value) == "table" then
		for _, Raw in Value do
			if type(Raw) ~= "table" then
				continue
			end

			local Kind = Raw.Kind
			local Name = Raw.Name

			if (Kind == "Service" or Kind == "Definition") and type(Name) == "string" and NamePolicy.IsIdentifier(Name) then
				table.insert(Imports, {Kind = Kind, Name = Name})
			end
		end
	end

	return Imports
end

local function IsBefore(Left: Definition, Right: Definition): boolean
	return if Left.Order == Right.Order then Left.Name < Right.Name else Left.Order < Right.Order
end

local function CloneImports(Imports: {Import}): {Import}
	local Copy: {Import} = {}

	for _, Import in Imports do
		table.insert(Copy, {Kind = Import.Kind, Name = Import.Name})
	end

	return Copy
end

-- Indexes Spelling (the name or an alias of Definition) by its lowercase form and by every local name an import of it
-- may get.
local function IndexSpelling(Catalog: Catalog, Definition: Definition, Spelling: string)
	Catalog.BySpelling[string.lower(Spelling)] = Definition

	for _, Mode in CaseModes do
		local LocalName = NamePolicy.ToImportAlias(Spelling, Mode)

		if LocalName then
			Catalog.ByLocalName[string.lower(LocalName)] = Definition
		end
	end
end

-- The saved list as definitions; the built-in ones while nothing is saved. Malformed entries and names already
-- used are dropped.
local function Read(Value: Schema.Variant): {Definition}
	local Records = BuiltinRecords

	if type(Value) == "table" then
		Records = {}

		for _, Raw in Value do
			if type(Raw) == "table" then
				table.insert(Records, Raw)
			end
		end
	end

	local List: {Definition} = {}
	local Taken: {[string]: boolean} = {}
	local LastOrder = 0

	for _, Record in Records do
		local Name = ReadString(Record, "Name")

		if not Name or not NamePolicy.IsIdentifier(Name) then
			continue
		end

		local NameKey = string.lower(Name)

		if Taken[NameKey] then
			continue
		end

		Taken[NameKey] = true

		local Aliases: {string} = {}

		if type(Record.Aliases) == "table" then
			for _, Alias in Record.Aliases do
				if type(Alias) ~= "string" or not NamePolicy.IsIdentifier(Alias) then
					continue
				end

				local AliasKey = string.lower(Alias)

				if not Taken[AliasKey] then
					Taken[AliasKey] = true
					table.insert(Aliases, Alias)
				end
			end
		end

		local Order = if type(Record.Order) == "number" and math.isfinite(Record.Order) then Record.Order else LastOrder + 1

		LastOrder = Order
		table.insert(List, {
			Name = Name,
			Detail = ReadString(Record, "Detail") or "",
			Expression = ReadString(Record, "Expression") or "",
			Context = {
				Client = Record.Client ~= false,
				Server = Record.Server ~= false,
				Plugin = Record.Plugin ~= false,
			},
			Kind = ReadString(Record, "Kind"),
			Identity = ReadString(Record, "Identity") or Name,
			Aliases = Aliases,
			Order = Order,
			Imports = ReadImports(Record.Imports),
			Builtin = ReadString(Record, "Builtin"),
		})
	end

	table.sort(List, IsBefore)

	return List
end

-- The list as it is saved.
local function Write(List: {Definition}): {Schema.Variant}
	local Records: {Schema.Variant} = {}

	for _, Definition in List do
		local Imports: {Schema.Variant} = {}

		for _, Import in Definition.Imports do
			table.insert(Imports, {Kind = Import.Kind, Name = Import.Name} :: Record)
		end

		table.insert(Records, {
			Name = Definition.Name,
			Detail = Definition.Detail,
			Expression = Definition.Expression,
			Kind = Definition.Kind,
			Identity = if Definition.Identity ~= Definition.Name then Definition.Identity else nil,
			Client = Definition.Context.Client,
			Server = Definition.Context.Server,
			Plugin = Definition.Context.Plugin,
			Aliases = table.clone(Definition.Aliases) :: {Schema.Variant},
			Order = Definition.Order,
			Imports = Imports,
			Builtin = Definition.Builtin,
		} :: Record)
	end

	return Records
end

-- Names of the definitions on an import cycle, among Finished (by name).
local function FindCycles(Finished: {[string]: Definition}): {[string]: boolean}
	local Cyclic: {[string]: boolean} = {}
	local Done: {[string]: boolean} = {}
	local Path: {string} = {}
	local OnPath: {[string]: number} = {}

	local function Visit(Name: string)
		local Definition = Finished[Name]

		if not Definition or Done[Name] then
			return
		end

		local Start = OnPath[Name]

		if Start then
			for Index = Start, #Path do
				Cyclic[Path[Index]] = true
			end

			return
		end

		table.insert(Path, Name)
		OnPath[Name] = #Path

		for _, Import in Definition.Imports do
			if Import.Kind == "Definition" then
				Visit(Import.Name)
			end
		end

		table.remove(Path)
		OnPath[Name] = nil
		Done[Name] = true
	end

	for Name in Finished do
		Visit(Name)
	end

	return Cyclic
end

local function Index(List: {Definition}): Catalog
	local Catalog = {
		List = List,
		Usable = {},
		ByName = {},
		BySpelling = {},
		ByLocalName = {},
		ByIdentity = {},
	} :: Catalog
	local Finished: {[string]: Definition} = {}

	for _, Definition in List do
		if Definition.Expression ~= "" then
			Finished[Definition.Name] = Definition
		end
	end

	local Cyclic = FindCycles(Finished)

	for _, Definition in List do
		if Definition.Expression == "" or Cyclic[Definition.Name] then
			continue
		end

		table.insert(Catalog.Usable, Definition)
		Catalog.ByName[Definition.Name] = Definition

		local Group = Catalog.ByIdentity[Definition.Identity] or {}

		table.insert(Group, Definition)
		Catalog.ByIdentity[Definition.Identity] = Group
		IndexSpelling(Catalog, Definition, Definition.Name)

		for _, Alias in Definition.Aliases do
			IndexSpelling(Catalog, Definition, Alias)
		end
	end

	return Catalog
end

-- The expression with each <$N> placeholder written as the name of import N (unknown N stay placeholders).
local function Expand(Expression: string, Imports: {Import}): string
	local Names: {[string]: string} = {}

	for Index, Import in Imports do
		Names[tostring(Index)] = Import.Name
	end

	return (string.gsub(Expression, "<%$(%d+)>", Names))
end

-- The expression with each import it reads by name written as that import's <$N> placeholder.
local function Compact(Expression: string, Imports: {Import}): string
	local Placeholders: {[string]: string} = {}

	for Index, Import in Imports do
		Placeholders[Import.Name] = Placeholders[Import.Name] or `<${Index}>`
	end

	return Identifiers.Replace(Expression, Placeholders)
end

local function ToDraft(Definition: Definition, Spaced: boolean): Draft
	return {
		Name = Definition.Name,
		Detail = Definition.Detail,
		Expression = Expand(Definition.Expression, Definition.Imports),
		Kind = Definition.Kind or "",
		Client = Definition.Context.Client,
		Server = Definition.Context.Server,
		Plugin = Definition.Context.Plugin,
		Imports = CloneImports(Definition.Imports),
		Aliases = table.clone(Definition.Aliases),
		Builtin = Definition.Builtin,
		Identity = if Definition.Identity ~= Definition.Name then Definition.Identity else nil,
		Spaced = Spaced,
	}
end

-- The list as drafts, in order; a gap in the numbering marks the definition after it Spaced.
local function ToDrafts(List: {Definition}): {Draft}
	local Drafts: {Draft} = {}

	for Index, Definition in List do
		local Previous = List[Index - 1]

		table.insert(Drafts, ToDraft(Definition, Previous ~= nil and Definition.Order - Previous.Order > 1))
	end

	return Drafts
end

-- Drafts as definitions: numbered by position, one extra step above each spaced draft.
local function FromDrafts(Drafts: {Draft}): {Definition}
	local List: {Definition} = {}
	local Order = 0

	for _, Draft in Drafts do
		Order += if Draft.Spaced then 2 else 1
		table.insert(List, {
			Name = Draft.Name,
			Detail = Draft.Detail,
			Expression = Compact(Draft.Expression, Draft.Imports),
			Context = {Client = Draft.Client, Server = Draft.Server, Plugin = Draft.Plugin},
			Kind = if Draft.Kind ~= "" then Draft.Kind else nil,
			Identity = Draft.Identity or Draft.Name,
			Aliases = table.clone(Draft.Aliases),
			Order = Order,
			Imports = CloneImports(Draft.Imports),
			Builtin = Draft.Builtin,
		})
	end

	return List
end

-- The built-in definitions as drafts (not spaced), by name.
local BuiltinDrafts: {[string]: Draft} = {}

for _, Definition in Read(nil) do
	BuiltinDrafts[Definition.Name] = ToDraft(Definition, false)
end

-- A copy of the built-in definition Name as a draft, to reset an edited copy to.
local function BuiltinDraft(Name: string, Spaced: boolean): Draft?
	local Builtin = BuiltinDrafts[Name]

	if not Builtin then
		return nil
	end

	local Draft = table.clone(Builtin)

	Draft.Imports = CloneImports(Builtin.Imports)
	Draft.Aliases = table.clone(Builtin.Aliases)
	Draft.Spaced = Spaced

	return Draft
end

-- Whether two drafts define the same thing (position aside).
local function IsSameDraft(Left: Draft, Right: Draft): boolean
	if Left.Name ~= Right.Name
		or Left.Identity ~= Right.Identity
		or Left.Detail ~= Right.Detail
		or Left.Expression ~= Right.Expression
		or Left.Kind ~= Right.Kind
		or Left.Client ~= Right.Client
		or Left.Server ~= Right.Server
		or Left.Plugin ~= Right.Plugin
		or #Left.Imports ~= #Right.Imports
		or #Left.Aliases ~= #Right.Aliases
	then
		return false
	end

	for Index, Import in Left.Imports do
		if Import.Kind ~= Right.Imports[Index].Kind or Import.Name ~= Right.Imports[Index].Name then
			return false
		end
	end

	for Index, Alias in Left.Aliases do
		if Alias ~= Right.Aliases[Index] then
			return false
		end
	end

	return true
end

return {
	BuiltinDraft = BuiltinDraft,
	FromDrafts = FromDrafts,
	Index = Index,
	IsSameDraft = IsSameDraft,
	Read = Read,
	ToDrafts = ToDrafts,
	Write = Write,
}
