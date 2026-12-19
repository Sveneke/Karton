--!strict
--[[
	TeamService (karton-match)

	Owns team assignment and the one viewer-relative friend-or-foe rule. Colors are relative: every
	client renders its own side light blue and everyone else bright orange, so the server only tracks
	which team a player is on.

	Build 01 is Free For All (and solo Practice): nobody has a team, every other player is an Opponent.
	Team Deathmatch assignment (AutoAssign) is kept for Build 03.
]]

local Players = game:GetService("Players")
local Teams = game:GetService("Teams")

local TeamService = {
	Priority = 10,
	TeamsEnabled = false, -- set by GameModeService.SetupMode
}

export type Relationship = "Self" | "Friendly" | "Opponent"

local teamA: Team
local teamB: Team

local function makeTeam(name: string, color: BrickColor): Team
	local team = Teams:FindFirstChild(name) :: Team?
	if not team then
		local t = Instance.new("Team")
		t.Name = name
		t.TeamColor = color
		t.AutoAssignable = false
		t.Parent = Teams
		team = t
	end
	return team :: Team
end

function TeamService.Init(_registry)
	teamA = makeTeam("Alpha", BrickColor.new("Pastel Blue"))
	teamB = makeTeam("Bravo", BrickColor.new("Deep orange"))
end

-- Puts the player on the smaller team (Build 03, TDM only).
function TeamService.AutoAssign(player: Player)
	local countA = #teamA:GetPlayers()
	local countB = #teamB:GetPlayers()
	player.Neutral = false
	player.Team = if countA <= countB then teamA else teamB
end

function TeamService.ClearTeams()
	for _, player in Players:GetPlayers() do
		player.Team = nil
		player.Neutral = true
	end
end

-- Called by GameModeService on every mode setup (and for late joiners).
function TeamService.Apply(player: Player)
	if TeamService.TeamsEnabled then
		if player.Team == nil then
			TeamService.AutoAssign(player)
		end
	else
		player.Team = nil
		player.Neutral = true
	end
end

-- How `viewer` should see `other`. In FFA / Practice every other player is an Opponent.
function TeamService.Relationship(viewer: Player, other: Player): Relationship
	if viewer == other then
		return "Self"
	end
	if TeamService.TeamsEnabled and viewer.Team ~= nil and viewer.Team == other.Team then
		return "Friendly"
	end
	return "Opponent"
end

function TeamService.AreEnemies(a: Player, b: Player, teamsEnabled: boolean?): boolean
	if a == b then
		return false
	end
	local enabled = if teamsEnabled == nil then TeamService.TeamsEnabled else teamsEnabled
	if not enabled then
		return true
	end
	return a.Team ~= b.Team
end

return TeamService
