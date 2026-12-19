--!strict
--[[
	Match (karton-match): phase timings, spawning and practice values.
	ALL VALUES ARE TEMPORARY TEST VALUES (Build 01). Keep transitions tiny; tune after playtesting.
]]

local Match = {
	MinPlayersForRound = 2, -- below this the server stays in solo Practice (TEMP)
	-- Build 01 rotation is FFA only. TDM data stays in GameModes and joins the rotation in Build 03.
	Rotation = { "FreeForAll" },
	PracticeModeId = "Practice",

	StartingTime = 2, -- seconds: everyone respawned at protected pads, combat off (TEMP)
	EndingTime = 3, -- seconds: winner shown, combat off, then straight into the next round (TEMP)
	PollInterval = 0.2, -- seconds between server-side end-condition checks (TEMP)

	StartingWeapon = "Rifle", -- equipped on every spawn (TEMP: no loadouts yet)
	SpawnProtection = 1.5, -- seconds of invisible ForceField after each spawn (TEMP)
	PracticeSpawnGroup = "A", -- practice spawns use this pad group (faces the routes)
	SpawnReserveSeconds = 1.0, -- a pad just used counts as occupied for this long (TEMP)

	PracticeTarget = {
		MaxHealth = 100, -- TEMP
		RespawnDelay = 1.5, -- seconds after death before a new target (new LifeId) appears (TEMP)
		RemoveDelay = 0.25, -- seconds the dead target stays visible before it is removed (TEMP)
	},
}

return Match
