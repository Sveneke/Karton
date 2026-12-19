--!strict
--[[
	DestructionService

	Destructible environment. Parts tagged "Destructible" (CollectionService) will break
	apart when damaged by explosions or weapons.

	Status: stub. Only counts tagged parts; breaking/fracturing and map reset are TODO.
]]

local CollectionService = game:GetService("CollectionService")

local DestructionService = {}

local TAG = "Destructible"

function DestructionService.Start()
	print(`[Karton] DestructionService: {#CollectionService:GetTagged(TAG)} destructible parts`)
end

return DestructionService
