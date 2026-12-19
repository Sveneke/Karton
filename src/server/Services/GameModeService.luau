--!strict
--[[
	GameModeService

	Applies the rules of the current game mode (Team Deathmatch, Free For All, ...).
	Mode data lives in Shared.Config.GameModes.

	Status: skeleton. Picks a mode and waits out the time limit; kill scoring is TODO.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameModes = require(Shared.Config.GameModes)
local Types = require(Shared.Types)

local GameModeService = {
	Priority = 40,
	Current = nil :: Types.GameModeDef?,
}

local TeamService
local rotation = { "TeamDeathmatch", "FreeForAll" }
local rotationIndex = 0

function GameModeService.Init(registry)
	TeamService = registry.TeamService
end

function GameModeService.PickNextMode(): Types.GameModeDef
	rotationIndex = rotationIndex % #rotation + 1
	return GameModes[rotation[rotationIndex]]
end

function GameModeService.SetupMode(mode: Types.GameModeDef)
	GameModeService.Current = mode
	if mode.Teams then
		for _, player in Players:GetPlayers() do
			TeamService.AutoAssign(player)
		end
	else
		TeamService.ClearTeams()
	end
end

function GameModeService.RunUntilFinished(mode: Types.GameModeDef)
	-- TODO: end early when a player/team reaches mode.ScoreToWin.
	task.wait(mode.TimeLimit)
end

function GameModeService.Cleanup()
	GameModeService.Current = nil
end

return GameModeService
