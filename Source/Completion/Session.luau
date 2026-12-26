--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
	Purpose:
		Owns one completion request's mutable assembly state.
		Providers use this seam without knowing how items are deduplicated or limited.

	Invariants:
		- Labels are unique within one session.
		- A candidate named like an item already offered is labelled with its location; one named like a host item
		  is not offered.
		- Existing host items are treated as already emitted.
		- Existing host items do not count toward the plugin item limit.
]]

const CompletionContext = require("./Context")
const Constants = require("./Constants")
const EditPlan = require("./EditPlan")
const CompletionItems = require("./Items")

const DocumentRegistry = require("@Documents/Registry")
const ProjectCandidates = require("@Project/Candidates")
const ProjectIndex = require("@Project/Index")
const SettingsStore = require("@Settings/Store")

export type Session = {
	Settings: SettingsStore.Store,
	Project: ProjectIndex.Index,
	Cache: DocumentRegistry.Cache,
	Context: CompletionContext.Result,
	Append: (Session, CompletionItems.Item) -> boolean,
	AppendCandidate: (Session, ProjectCandidates.Candidate, string, EditPlan.TextEdit, CompletionItems.Pending?) -> boolean,
	CanAdd: (Session, string, string?) -> boolean,
	GetCandidateLabel: (Session, ProjectCandidates.Candidate) -> string?,
	GetItems: (Session) -> {CompletionItems.Item},
	IsFull: (Session) -> boolean,
}

type SessionData = Session & {
	Items: {CompletionItems.Item},
	HostLabels: {[string]: boolean},
	BlockedLabels: {[string]: boolean},
	SameNameCount: number,
}

const function CanAdd(self: Session, Label: string, InsertText: string?): boolean
	const Data = self :: SessionData

	return #Data.Items < Constants.ItemLimit
		and not Data.BlockedLabels[Label]
		and (InsertText == nil or InsertText == Label or not Data.BlockedLabels[InsertText])
end

-- The label to offer the candidate under, or nil when it cannot be offered. The first candidate of a name gets the
-- plain name; later ones add their parent's path (`Trove (ReplicatedStorage/Packages)`) while the typed word is
-- part of the name.
const function GetCandidateLabel(self: Session, Candidate: ProjectCandidates.Candidate): string?
	const Data = self :: SessionData
	const Label = CompletionItems.GetCandidateName(Candidate)
	const ImportName = Candidate.ImportName

	if CanAdd(self, Label, ImportName) then
		return Label
	elseif #Data.Items >= Constants.ItemLimit
		or Data.SameNameCount >= Constants.SameNameLimit
		or Data.HostLabels[Label]
		or Data.HostLabels[ImportName]
		or #Candidate.Path < 2
	then
		return nil
	end

	const SearchKey = self.Context.SearchKey

	if SearchKey == "" or not string.find(string.lower(Label), SearchKey, 1, true) then
		return nil
	end

	const LocatedLabel = `{Label} ({table.concat(Candidate.Path, "/", 1, #Candidate.Path - 1)})`

	return if Data.BlockedLabels[LocatedLabel] then nil else LocatedLabel
end

-- Returns whether the item limit was reached.
const function Append(self: Session, Item: CompletionItems.Item): boolean
	const Data = self :: SessionData

	Data.BlockedLabels[Item.label] = true
	Data.Items[#Data.Items + 1] = Item

	return #Data.Items >= Constants.ItemLimit
end

-- Appends the candidate's item; Label comes from GetCandidateLabel. Returns whether the item limit was reached.
const function AppendCandidate(
	self: Session,
	Candidate: ProjectCandidates.Candidate,
	Label: string,
	Edit: EditPlan.TextEdit,
	Pending: CompletionItems.Pending?
): boolean
	if Label ~= CompletionItems.GetCandidateName(Candidate) then
		(self :: SessionData).SameNameCount += 1
	end

	return Append(self, CompletionItems.FromCandidate(Candidate, Label, self.Context, Edit, Pending))
end

const function GetItems(self: Session): {CompletionItems.Item}
	return (self :: SessionData).Items
end

const function IsFull(self: Session): boolean
	return #(self :: SessionData).Items >= Constants.ItemLimit
end

const function Build(
	Settings: SettingsStore.Store,
	Project: ProjectIndex.Index,
	Cache: DocumentRegistry.Cache,
	Context: CompletionContext.Result,
	ExistingItems: {CompletionContext.ResponseItem}?
): Session
	const Existing: {[string]: boolean} = {}

	if ExistingItems then
		for _, Item in ExistingItems do
			Existing[Item.label] = true

			const Edit = Item.textEdit

			if Edit and Edit.newText ~= "" then
				Existing[Edit.newText] = true
			end
		end
	end

	return {
		Settings = Settings,
		Project = Project,
		Cache = Cache,
		Context = Context,
		Items = {},
		HostLabels = Existing,
		BlockedLabels = table.clone(Existing),
		SameNameCount = 0,
		Append = Append,
		AppendCandidate = AppendCandidate,
		CanAdd = CanAdd,
		GetCandidateLabel = GetCandidateLabel,
		GetItems = GetItems,
		IsFull = IsFull,
	}
end

return Build
