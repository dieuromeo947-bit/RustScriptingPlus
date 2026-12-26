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

const EditPlan = require("@Completion/EditPlan")
const ImportPlan = require("@Completion/ImportPlan")
const CompletionSession = require("@Completion/Session")

const ProjectCandidates = require("@Project/Candidates")

const function Provide(Session: CompletionSession.Session)
	const Cache = Session.Cache
	const Context = Session.Context
	const HasVisibleReferences = Cache.Structure ~= nil
		and Cache.Structure:HasVisibleImportKind("Reference", Context.Position.Line)

	const function Visit(Candidate: ProjectCandidates.Candidate): boolean
		const Label = Session:GetCandidateLabel(Candidate)

		if not Label or ImportPlan.HasVisibleCandidate(Cache, Context, Candidate, HasVisibleReferences) then
			return false
		end

		if Context.ReferenceInlineDeclaration then
			const Edit = ImportPlan.BuildCandidateEdit({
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
