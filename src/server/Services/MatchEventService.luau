--!strict
--[[
	MatchEventService

	Rolls a random mid-match event roughly every minute while a match is in progress.
	Event list and timings in Shared.Config.MatchEvents.

	Status: picks and announces events; the events themselves have no gameplay effect yet.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local MatchEvents = require(Shared.Config.MatchEvents)
local Types = require(Shared.Types)

local MatchEventService = {}

local MatchService

local function pickWeighted(events: { Types.MatchEventDef }): Types.MatchEventDef?
	local total = 0
	for _, e in events do
		total += e.Weight
	end
	if total <= 0 then
		return nil
	end
	local roll = math.random() * total
	for _, e in events do
		roll -= e.Weight
		if roll <= 0 then
			return e
		end
	end
	return events[#events]
end

function MatchEventService.Init(registry)
	MatchService = registry.MatchService
end

function MatchEventService.Start()
	while true do
		local jitter = math.random(-MatchEvents.IntervalJitter, MatchEvents.IntervalJitter)
		task.wait(MatchEvents.Interval + jitter)
		if MatchService.Phase == "InProgress" then
			local event = pickWeighted(MatchEvents.Events)
			if event then
				print(`[Karton] Match event: {event.DisplayName}`)
				Net.Event("MatchEvent"):FireAllClients(event.Id, event.Duration)
				-- TODO: apply the event's effect and revert it after event.Duration.
			end
		end
	end
end

return MatchEventService
