--!strict
--!optimize 2

--[[
    Copyright (C) 2026 vantoanvh
    SPDX-License-Identifier: MPL-2.0
]]

--[[
    Purpose:
        Owns the interface's animation timings and the TweenService animations that styling transitions cannot do
        (layout changes such as collapsing, sliding pages and drag settling).

    Design Notes:
        The TweenInfos are created once at load and shared: style rules reference them as tokens, channels tween with
        them. A channel animates one aspect of one instance. Goals known up front are created once with the channel and
        replayed; goals only known at play time (measured heights, drop slots) get a new tween each time.
        Starting any tween on a channel cancels the one running, so two tweens never fight over the same properties.

    Invariants:
        Channels on the same instance never tween the same property.
        No style rule sets a property a channel tweens: a styled value would override the tween.
]]

local TweenService = game:GetService("TweenService")

export type Goal = {[string]: unknown}

export type Channel = {
	Play: (Channel, Name: string) -> (),
	To: (Channel, Goal: Goal, Info: TweenInfo?) -> (),
	-- Cancels the running tween, leaving the properties where it got to, so they can be set directly.
	Stop: (Channel) -> (),
	Destroy: (Channel) -> (),
}

type ChannelData = Channel & {
	Object: Instance,
	Info: TweenInfo,
	Prepared: {[string]: Tween},
	Current: Tween?,
	Measured: Tween?,
}

local function Run(Data: ChannelData, Next: Tween)
	local Current = Data.Current

	if Current then
		if Current == Next and Current.PlaybackState == Enum.PlaybackState.Playing then
			return
		end

		Current:Cancel()
	end

	Data.Current = Next
	Next:Play()
end

-- Plays a goal prepared with the channel.
local function Play(self: Channel, Name: string)
	local Data = self :: ChannelData

	Run(Data, Data.Prepared[Name])
end

-- Plays a goal known only now (with the channel's timing unless Info is given); the previous one of these is destroyed
-- once replaced.
local function To(self: Channel, Goal: Goal, Info: TweenInfo?)
	local Data = self :: ChannelData
	local Next = TweenService:Create(Data.Object, Info or Data.Info, Goal)
	local Previous = Data.Measured

	Run(Data, Next)
	Data.Measured = Next

	if Previous then
		Previous:Destroy()
	end
end

local function Stop(self: Channel)
	local Data = self :: ChannelData

	local Current = Data.Current

	if Current then
		Current:Cancel()
	end

	Data.Current = nil
end

local function Destroy(self: Channel)
	local Data = self :: ChannelData

	Stop(Data)

	for _, Prepared in Data.Prepared do
		Prepared:Destroy()
	end

	local Measured = Data.Measured

	if Measured then
		Measured:Destroy()
	end

	table.clear(Data.Prepared)
	Data.Measured = nil
end

-- A channel tweening Object with Info; Goals are created now and replayed by name.
local function CreateChannel(Object: Instance, Info: TweenInfo, Goals: {[string]: Goal}?): Channel
	local Prepared: {[string]: Tween} = {}

	if Goals then
		for Name, Goal in Goals do
			Prepared[Name] = TweenService:Create(Object, Info, Goal)
		end
	end

	return {
		Object = Object,
		Info = Info,
		Prepared = Prepared,
		Current = nil,
		Measured = nil,
		Play = Play,
		To = To,
		Stop = Stop,
		Destroy = Destroy,
	}
end

return {
	Fast = TweenInfo.new(0.13, Enum.EasingStyle.Quart),
	Smooth = TweenInfo.new(0.2, Enum.EasingStyle.Quart),
	Slow = TweenInfo.new(0.3, Enum.EasingStyle.Quart),
	Bounce = TweenInfo.new(0.13, Enum.EasingStyle.Back),

	Channel = CreateChannel,
}
