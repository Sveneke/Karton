--!strict
--[[
	GameModeService (karton-match)

	Mode lookup, rotation and per-mode setup. Mode data lives in Shared.Config.GameModes; the rotation
	and phase timings live in Shared.Config.Match. MatchService drives the round loop and the
	server-controlled end condition (Shared.Rules.RoundRules).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local GameModes = require(Shared.Config.GameModes)
local MatchConfig = require(Shared.Config.Match)
local Types = require(Shared.Types)

local GameModeService = {
	Priority = 40,
	Current = nil :: Types.GameModeDef?,
}

local TeamService
local rotationIndex = 0

function GameModeService.Init(registry)
	TeamService = registry.TeamService
end

function GameModeService.Get(id: string): Types.GameModeDef
	local mode = GameModes[id]
	assert(mode, `Unknown game mode {id}`)
	return mode
end

function GameModeService.Practice(): Types.GameModeDef
	return GameModeService.Get(MatchConfig.PracticeModeId)
end

function GameModeService.PickNextMode(): Types.GameModeDef
	local rotation = MatchConfig.Rotation
	rotationIndex = rotationIndex % #rotation + 1
	return GameModeService.Get(rotation[rotationIndex])
end

function GameModeService.SetupMode(mode: Types.GameModeDef)
	GameModeService.Current = mode
	TeamService.TeamsEnabled = mode.Teams
	if mode.Teams then
		for _, player in Players:GetPlayers() do
			TeamService.AutoAssign(player)
		end
	else
		TeamService.ClearTeams()
	end
end

-- Late joiner: put them on the right side for the current mode.
function GameModeService.ApplyToPlayer(player: Player)
	TeamService.Apply(player)
end

function GameModeService.RespawnTime(): number
	local mode = GameModeService.Current
	return if mode then mode.RespawnTime else GameModeService.Practice().RespawnTime
end

return GameModeService
