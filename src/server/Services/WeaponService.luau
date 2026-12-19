--!strict
--[[
	WeaponService

	Server-authoritative weapon handling: validates shot requests from clients, raycasts,
	applies damage and reports hits. Weapon stats live in Shared.Config.WeaponPacks.

	Status: stub. Receives FireWeapon and validates the weapon id; raycasting/damage is TODO.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Weapons = require(Shared.Config.WeaponPacks)

local WeaponService = {}

function WeaponService.Start()
	Net.Event("FireWeapon").OnServerEvent:Connect(function(player, weaponId, _origin, _direction)
		if typeof(weaponId) ~= "string" or not Weapons[weaponId] then
			return
		end
		-- TODO: fire-rate check, lag-compensated raycast, damage, HitConfirmed, EconomyService reward.
		local _ = player
	end)
end

return WeaponService
