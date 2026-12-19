--!strict
--[[
	UltimateService

	Seven Cardinal Sins ultimates: players select a sin, a shared countdown runs, and when it
	hits zero everyone can activate. Config in Shared.Config.Ultimates.

	Status: stub. Accepts sin selection; countdown, activation and boosts are TODO.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Ultimates = require(Shared.Config.Ultimates)

local UltimateService = {}

local selected: { [Player]: string } = {}

function UltimateService.Start()
	Net.Event("SelectUltimate").OnServerEvent:Connect(function(player, sinId)
		if typeof(sinId) == "string" and Ultimates.Sins[sinId] then
			selected[player] = sinId
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		selected[player] = nil
	end)
end

function UltimateService.GetSelected(player: Player): string?
	return selected[player]
end

return UltimateService
