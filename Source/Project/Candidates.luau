--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Defines the project candidate record and builds candidates from instances and definition names.
        Applies the no-import tag and custom-name attribute so every index agrees on which objects are importable.

    Invariants:
        - Each candidate gets its own Serial, so orderings can break ties between objects with the same path.
        - Option caches live for one synchronous indexing pass, so the tree they describe cannot change under them.
        - Option caches are filled only for ancestors of the objects asked about, so a leaf adds no cache entry.
]]

local NamePolicy = require("@Shared/NamePolicy")

export type Kind = "Service" | "Module" | "Reference" | "Definition"

export type ObjectOptions = {
	NoImportTag: string,
	CustomNameAttribute: string,
	AllowedCache: {[Instance]: boolean},
	PathCache: {[Instance]: PathEntry},
}

export type PathEntry = {
	Path: {string},
	Text: string,
}

export type Candidate = {
	Kind: Kind,
	Object: Instance?,
	Path: { string },
	Name: string,
	ImportName: string,
	Detail: string,
	SearchKey: string,
	Identity: string,
	Flags: number,
	Serial: number,
	AbsoluteIdentities: {[string]: string}?,
}

local NextSerial = 0

-- Whether neither the object nor an ancestor below the tree root carries the tag.
local function IsAllowed(Object: Instance, Tag: string, Cache: {[Instance]: boolean}): boolean
	local Parent = Object.Parent

	if not Parent then
		return true
	elseif Object:HasTag(Tag) then
		return false
	end

	local Allowed = Cache[Parent]

	if Allowed == nil then
		Allowed = IsAllowed(Parent, Tag, Cache)
		Cache[Parent] = Allowed
	end

	return Allowed
end

-- Returns the object's path and its `/`-joined text, extending the parent's cached path so each ancestor is read once per pass.
local function ReadPath(Object: Instance, Name: string, Cache: {[Instance]: PathEntry}): ({string}, string)
	local Parent = Object.Parent

	if not Parent then
		return {}, ""
	end

	local ParentEntry = Cache[Parent]

	if not ParentEntry then
		local ParentPath, ParentText = ReadPath(Parent, Parent.Name, Cache)

		ParentEntry = {Path = ParentPath, Text = ParentText}
		Cache[Parent] = ParentEntry
	end

	local Path = table.clone(ParentEntry.Path)

	Path[#Path + 1] = Name

	return Path, if #Path == 1 then Name else `{ParentEntry.Text}/{Name}`
end

local function BuildObjectCandidate(
	Kind: Kind,
	Object: Instance,
	Mode: NamePolicy.CaseMode,
	Options: ObjectOptions
): Candidate?
	if Options.NoImportTag ~= "" and not IsAllowed(Object, Options.NoImportTag, Options.AllowedCache) then
		return nil
	end

	local ObjectName = Object.Name
	local CustomName = if Options.CustomNameAttribute == "" then nil else Object:GetAttribute(Options.CustomNameAttribute)
	local Name = if type(CustomName) == "string" and CustomName ~= "" then CustomName else ObjectName
	-- A custom name that cannot become an identifier falls back to the object's own name.
	local ImportName = NamePolicy.ToImportAlias(Name, Mode)
		or (if Name ~= ObjectName then NamePolicy.ToImportAlias(ObjectName, Mode) else nil)

	if not ImportName then
		return nil
	end

	local Path, PathText = ReadPath(Object, ObjectName, Options.PathCache)
	local SearchText = if PathText == "" then Name elseif Name == ObjectName then PathText else `{Name} {PathText}`

	NextSerial += 1

	return {
		Kind = Kind,
		Object = Object,
		Path = Path,
		Name = Name,
		ImportName = ImportName,
		Detail = PathText,
		SearchKey = string.lower(SearchText),
		Identity = `{Kind}:{if PathText == "" then ObjectName else PathText}`,
		Flags = 0,
		Serial = NextSerial,
	}
end

local function FromModule(
	Object: Instance,
	Mode: NamePolicy.CaseMode,
	Options: ObjectOptions
): Candidate?
	return BuildObjectCandidate("Module", Object, Mode, Options)
end

local function FromReference(
	Object: Instance,
	Mode: NamePolicy.CaseMode,
	Options: ObjectOptions
): Candidate?
	return BuildObjectCandidate("Reference", Object, Mode, Options)
end

local function FromDefinition(
	Name: string,
	Mode: NamePolicy.CaseMode,
	Flags: number?,
	LocalName: string?
): Candidate?
	local ImportName = NamePolicy.ToImportAlias(LocalName or Name, Mode)

	if not ImportName then
		return nil
	end

	local Path: {string} = {}

	NextSerial += 1

	return {
		Kind = "Definition",
		Object = nil,
		Path = Path,
		Name = Name,
		ImportName = ImportName,
		Detail = "",
		SearchKey = string.lower(`{Name} {LocalName or Name}`),
		Identity = `Definition:{Name}`,
		Flags = Flags or 0,
		Serial = NextSerial,
	}
end

return {
	FromDefinition = FromDefinition,
	FromModule = FromModule,
	FromReference = FromReference,
}
