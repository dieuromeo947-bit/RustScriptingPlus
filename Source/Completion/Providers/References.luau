--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Offers indexed project instances as reference completions.
        Does not traverse the hierarchy during autocomplete; paths come from the project cache.
]]

local EditPlan = require("@Completion/EditPlan")
local ImportPlan = require("@Completion/ImportPlan")
local CompletionSession = require("@Completion/Session")

local ProjectCandidates = require("@Project/Candidates")

local function Provide(Session: CompletionSession.Session)
	local Cache = Session.Cache
	local Context = Session.Context
	local HasVisibleReferences = Cache.Structure ~= nil
		and Cache.Structure:HasVisibleImportKind("Reference", Context.Position.Line)

	local function Visit(Candidate: ProjectCandidates.Candidate): boolean
		local Label = Session:GetCandidateLabel(Candidate)

		if not Label or ImportPlan.HasVisibleCandidate(Cache, Context, Candidate, HasVisibleReferences) then
			return false
		end

		if Context.ReferenceInlineDeclaration then
			local Edit = ImportPlan.BuildCandidateEdit({
				Settings = Session.Settings,
				Cache = Cache,
				Context = Context,
				Candidate = Candidate,
			})

			return Session:AppendCandidate(Candidate, Label, Edit, nil)
		end

		return Session:AppendCandidate(Candidate, Label, EditPlan.BuildReplaceEdit(Context, Candidate.ImportName), Candidate)
	end

	Session.Project:ForEachMatchingReferences(Context.SearchKey, Context.IsExplicit, Visit)
end

return Provide
