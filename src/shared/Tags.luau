--!strict
--[[
	Tags

	The one list of CollectionService tags and Instance attributes that systems use to talk about
	the world and characters. Owned by the lead: add a name here before using it anywhere else.
]]

local Tags = {
	-- CollectionService tags (world geometry, set by ArenaService)
	WallRun = "KartonWallRun", -- surfaces you can wallrun along
	GrappleAnchor = "KartonGrappleAnchor", -- parts the shoulder grapple can attach to
	Destructible = "Destructible", -- parts DestructionService can break (kept from the skeleton)
	Spawn = "KartonSpawn", -- player spawn pads (attribute SpawnGroup = "A" | "B" ...)
	PracticeTargetSpawn = "KartonPracticeTargetSpawn", -- where the practice target stands, facing its LookVector
	Cosmetic = "KartonCosmetic", -- visuals only: never collide, never block shots (also set CanQuery = false)
	PracticeTarget = "KartonPracticeTarget", -- the practice target model (a Model with a Humanoid)
}

local Attributes = {
	-- On every damageable Model (player character or practice target), set by the server at spawn.
	LifeId = "KartonLifeId", -- number, unique per life; one elimination per LifeId

	-- On player characters, set by the server (replicates to everyone; cosmetic use only).
	GrapplePhase = "KartonGrapplePhase", -- Types.GrapplePhase
	GrapplePoint = "KartonGrapplePoint", -- Vector3 world anchor point while attached
	MoveState = "KartonMoveState", -- Types.MoveState, throttled from the owning client
	Reloading = "KartonReloading", -- boolean, set by WeaponService (cosmetic: third-person reload pose)
	RecoveredAt = "KartonRecoveredAt", -- number (workspace:GetServerTimeNow()) when fall recovery teleported you

	-- On Destructible parts
	Health = "KartonHealth",

	-- On spawn pads
	SpawnGroup = "KartonSpawnGroup",
}

return {
	Tags = Tags,
	Attributes = Attributes,
}
