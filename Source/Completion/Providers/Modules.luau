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

const EditPlan = require("@Completion/EditPlan")
const ImportPlan = require("@Completion/ImportPlan")
const CompletionSession = require("@Completion/Session")

const ProjectCandidates = require("@Project/Candidates")

const function Provide(Session: CompletionSession.Session)
	const Context = Session.Context
	const Cache = Session.Cache
	const HasVisibleModules = Cache.Structure ~= nil
		and Cache.Structure:HasVisibleImportKind("Module", Context.Position.Line)

	const function Visit(Candidate: ProjectCandidates.Candidate): boolean
		const Label = Session:GetCandidateLabel(Candidate)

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
