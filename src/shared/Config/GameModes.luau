--!strict
local Types = require(script.Parent.Parent.Types)

-- Game mode definitions. Add a new mode by adding an entry here and a rules module
-- in ServerScriptService.Server.Services.GameModeService (see GameModeService.luau).
local GameModes: { [string]: Types.GameModeDef } = {
	TeamDeathmatch = {
		Id = "TeamDeathmatch",
		DisplayName = "Team Deathmatch",
		Teams = true,
		ScoreToWin = 50,
		TimeLimit = 300,
		RespawnTime = 2,
		MinPlayers = 2,
	},
	FreeForAll = {
		Id = "FreeForAll",
		DisplayName = "Free For All",
		Teams = false,
		ScoreToWin = 25,
		TimeLimit = 300,
		RespawnTime = 1.5,
		MinPlayers = 2,
	},
}

return GameModes
