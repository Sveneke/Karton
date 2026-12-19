--!strict
--[[
	EconomyService

	Money, trickshot bonuses and stacking multipliers. Config in Shared.Config.Economy.

	Status: stub. Tracks per-player money in memory; trickshot detection and saving are TODO.
]]

local Players = game:GetService("Players")

local EconomyService = {}

local money: { [Player]: number } = {}

function EconomyService.Start()
	Players.PlayerAdded:Connect(function(player)
		money[player] = 0
	end)
	for _, player in Players:GetPlayers() do
		money[player] = money[player] or 0
	end
	Players.PlayerRemoving:Connect(function(player)
		money[player] = nil
	end)
end

function EconomyService.Get(player: Player): number
	return money[player] or 0
end

function EconomyService.Add(player: Player, amount: number)
	money[player] = (money[player] or 0) + amount
end

return EconomyService
