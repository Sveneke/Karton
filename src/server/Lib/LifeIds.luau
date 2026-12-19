--!strict
-- LifeIds (lead-owned): one counter for every damageable life on the server (players and practice
-- targets). Whoever spawns a damageable Model calls LifeIds.Assign(model) once per life.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Attributes = require(ReplicatedStorage:WaitForChild("Shared").Tags).Attributes

local LifeIds = {}

local nextId = 0

function LifeIds.Next(): number
	nextId += 1
	return nextId
end

function LifeIds.Assign(model: Model): number
	local id = LifeIds.Next()
	model:SetAttribute(Attributes.LifeId, id)
	return id
end

function LifeIds.Get(model: Model): number?
	local id = model:GetAttribute(Attributes.LifeId)
	return if typeof(id) == "number" then id else nil
end

return LifeIds
