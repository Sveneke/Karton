--!strict
--[[
	CharacterTintController

	Colors every character from the local player's point of view:
	teammates (and yourself) light blue, everyone else bright orange.
	In modes without teams every other player is an opponent.

	Status: tints the default Roblox body parts. Will be updated once the custom lanky
	characters exist.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local TeamColors = require(Shared.Config.Teams)

local CharacterTintController = {}

local localPlayer = Players.LocalPlayer

local function isFriendly(other: Player): boolean
	if other == localPlayer then
		return true
	end
	return localPlayer.Team ~= nil and other.Team == localPlayer.Team
end

local function tint(other: Player)
	local character = other.Character
	if not character then
		return
	end
	local color = if isFriendly(other) then TeamColors.Friendly.Color else TeamColors.Opponent.Color
	for _, part in character:GetChildren() do
		if part:IsA("BasePart") and part.Name ~= "HumanoidRootPart" then
			part.Color = color
		end
	end
end

local function retintAll()
	for _, other in Players:GetPlayers() do
		tint(other)
	end
end

local function watch(other: Player)
	other.CharacterAppearanceLoaded:Connect(function()
		tint(other)
	end)
	other.CharacterAdded:Connect(function(character)
		character:WaitForChild("Humanoid")
		tint(other)
	end)
	other:GetPropertyChangedSignal("Team"):Connect(function()
		if other == localPlayer then
			retintAll()
		else
			tint(other)
		end
	end)
	tint(other)
end

function CharacterTintController.Start()
	for _, other in Players:GetPlayers() do
		watch(other)
	end
	Players.PlayerAdded:Connect(watch)
end

return CharacterTintController
