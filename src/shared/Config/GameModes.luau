--!strict
local Types = require(script.Parent.Parent.Types)

-- Game mode definitions. ALL NUMBERS ARE TEMPORARY TEST VALUES (Build 01).
-- MatchService runs "Practice" while fewer than Config.Match.MinPlayersForRound players are present,
-- then rotates through Config.Match.Rotation (Build 01: FreeForAll only; TDM arrives in Build 03).
-- ScoreToWin / TimeLimit of 0 mean "no limit" (Practice).
local GameModes: { [string]: Types.GameModeDef } = {
	Practice = {
		Id = "Practice",
		DisplayName = "Practice",
		Teams = false,
		ScoreToWin = 0, -- no win condition
		TimeLimit = 0, -- no time limit
		RespawnTime = 1, -- TEMP
		MinPlayers = 1,
	},
	TeamDeathmatch = {
		Id = "TeamDeathmatch",
		DisplayName = "Team Deathmatch",
		Teams = true,
		ScoreToWin = 50, -- TEMP (Build 03)
		TimeLimit = 300, -- TEMP (Build 03)
		RespawnTime = 2, -- TEMP (Build 03)
		MinPlayers = 2,
	},
	FreeForAll = {
		Id = "FreeForAll",
		DisplayName = "Free For All",
		Teams = false,
		ScoreToWin = 10, -- TEMP test value
		TimeLimit = 180, -- TEMP test value, seconds
		RespawnTime = 1.5, -- TEMP test value, seconds
		MinPlayers = 2,
	},
}

return GameModes
