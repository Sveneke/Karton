--!strict
--[[
	MatchService

	Runs the match loop: Intermission -> Starting -> InProgress -> Ending -> (next match).
	Transitions are meant to be extremely fast; timings live in PHASE_TIMES.

	Status: skeleton. The loop runs and broadcasts phases; scoring and win checks are TODO.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Signal = require(Shared.Util.Signal)
local Types = require(Shared.Types)

local PHASE_TIMES = {
	Intermission = 8,
	Starting = 3,
	Ending = 5,
}

local MatchService = {
	Priority = 50,
	Phase = "Intermission" :: Types.MatchPhase,
	PhaseChanged = Signal.new() :: Signal.Signal<Types.MatchPhase>,
}

local GameModeService

local function setPhase(phase: Types.MatchPhase, extra: { [string]: any }?)
	MatchService.Phase = phase
	MatchService.PhaseChanged:Fire(phase)
	Net.Event("MatchState"):FireAllClients(phase, extra)
	print(`[Karton] Match phase: {phase}`)
end

function MatchService.Init(registry)
	GameModeService = registry.GameModeService
end

function MatchService.Start()
	while true do
		setPhase("Intermission", { Duration = PHASE_TIMES.Intermission })
		task.wait(PHASE_TIMES.Intermission)

		local mode = GameModeService.PickNextMode()
		if #Players:GetPlayers() < mode.MinPlayers then
			-- Not enough players yet: keep looping intermission. Solo testing still runs the loop.
			print(`[Karton] Waiting for players ({#Players:GetPlayers()}/{mode.MinPlayers})`)
		end

		setPhase("Starting", { Duration = PHASE_TIMES.Starting, Mode = mode.Id })
		GameModeService.SetupMode(mode)
		task.wait(PHASE_TIMES.Starting)

		setPhase("InProgress", { Duration = mode.TimeLimit, Mode = mode.Id })
		GameModeService.RunUntilFinished(mode)

		setPhase("Ending", { Duration = PHASE_TIMES.Ending })
		GameModeService.Cleanup()
		task.wait(PHASE_TIMES.Ending)
	end
end

return MatchService
