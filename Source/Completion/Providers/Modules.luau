--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Offers indexed project modules as require completions.
        Does not rescan module roots during autocomplete.
]]

local EditPlan = require("@Completion/EditPlan")
local ImportPlan = require("@Completion/ImportPlan")
local CompletionSession = require("@Completion/Session")

local ProjectCandidates = require("@Project/Candidates")

local function Provide(Session: CompletionSession.Session)
	local Context = Session.Context
	local Cache = Session.Cache
	local HasVisibleModules = Cache.Structure ~= nil
		and Cache.Structure:HasVisibleImportKind("Module", Context.Position.Line)

	local function Visit(Candidate: ProjectCandidates.Candidate): boolean
		local Label = Session:GetCandidateLabel(Candidate)

		if not Label or ImportPlan.HasVisibleCandidate(Cache, Context, Candidate, HasVisibleModules) then
			return false
		end

		return Session:AppendCandidate(Candidate, Label, EditPlan.BuildReplaceEdit(Context, Candidate.ImportName), Candidate)
	end

	if Context.IsTypeContext then
		Session.Project:ForEachModules(Visit)
	else
		Session.Project:ForEachMatchingModules(Context.SearchKey, Context.IsExplicit, Visit)
	end
end

return Provide
