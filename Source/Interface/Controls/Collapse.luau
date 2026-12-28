--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Clips content to an animated height: open shows all of it, closed shows none (Smooth). While open the height
        follows the content, so rows added, removed or growing inside slide the content below instead of jumping.

    Design Notes:
        The content sizes itself (AutomaticSize Y); the clip tweens its own height to match. The first measurement of
        a collapse not yet opened or closed applies at once, so content that starts open does not grow in when it
        appears; once SetOpen has been called, a late first measurement (content hidden until it opens) animates.
        A page being shown is still laying itself out for a few frames (rows measure after the sections holding
        them), so Settle marks its host for as long as the page takes to appear: nothing inside animates meanwhile.
        Content rules win over the content defaults here (priority 0), so a fixed-height row keeps its height.
        Once fully closed the clip is hidden, so list layouts skip it (no gap left behind for closed content).
]]

local Builder = require("@Interface/Builder")
local Motion = require("@Interface/Motion")
local Style = require("@Interface/Style")

export type Collapse = {
	Instance: Frame,
	SetOpen: (Open: boolean) -> (),
}

-- Marks an instance whose collapses size at once.
local SettlingAttribute = "CollapseSettling"

local Rules = {
	{Selector = ".Collapse", Properties = {ClipsDescendants = true}},
	{Selector = ".CollapseContent", Priority = 0, Properties = {Size = UDim2.fromScale(1, 0), AutomaticSize = Enum.AutomaticSize.Y}},
} :: {Style.Rule}

-- Whether Node is inside an instance being settled.
local function IsSettling(Node: Instance): boolean
	local Current = Node.Parent

	while Current do
		if Current:GetAttribute(SettlingAttribute) then
			return true
		end

		Current = Current.Parent
	end

	return false
end

-- Lets the collapses inside Host size at once for Seconds, while it is shown and lays itself out.
local function Settle(Host: Instance, Seconds: number)
	Host:SetAttribute(SettlingAttribute, true)
	task.delay(Seconds, function()
		Host:SetAttribute(SettlingAttribute, nil)
	end)
end

local function Create(Content: GuiObject, Open: boolean): Collapse
	local Clip = Builder.Create(Instance.new("Frame"), "Collapse", {Builder.Create(Content, "CollapseContent")})
	local Height = Motion.Channel(Clip, Motion.Smooth)
	local IsOpen = Open
	-- Until the first measurement or SetOpen.
	local Fresh = true
	local Stamp = 0

	local function Target(): UDim2
		return UDim2.new(1, 0, 0, if IsOpen then Content.AbsoluteSize.Y else 0)
	end

	local function SetOpen(Next: boolean)
		if Next == IsOpen then
			return
		end

		IsOpen = Next
		Fresh = false
		Stamp += 1

		local Current = Stamp

		if Next then
			Clip.Visible = true
		else
			task.delay(Motion.Smooth.Time, function()
				if Stamp == Current then
					Clip.Visible = false
				end
			end)
		end

		Height:To({Size = Target()})
	end

	Clip.Size = Target()
	Clip.Visible = Open
	Content:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		if Fresh or IsSettling(Clip) then
			Fresh = false
			Height:Stop()
			Clip.Size = Target()
		else
			Height:To({Size = Target()})
		end
	end)
	Clip.Destroying:Connect(function()
		Height:Destroy()
	end)

	return {
		Instance = Clip,
		SetOpen = SetOpen,
	}
end

return {
	Create = Create,
	Settle = Settle,
	Rules = Rules,
}
