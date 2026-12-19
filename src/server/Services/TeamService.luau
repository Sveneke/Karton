--!strict
--[[
	TeamService

	Owns team assignment. Colors are relative: every client renders its own team light blue
	and everyone else bright orange (see client CharacterTintController), so the server only
	tracks which team a player is on.
]]

local Players = game:GetService("Players")
local Teams = game:GetService("Teams")

local TeamService = {
	Priority = 10,
}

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

-- Puts the player on the smaller team.
function TeamService.AutoAssign(player: Player)
	local countA = #teamA:GetPlayers()
	local countB = #teamB:GetPlayers()
	player.Team = if countA <= countB then teamA else teamB
end

function TeamService.ClearTeams()
	for _, player in Players:GetPlayers() do
		player.Team = nil
	end
end

function TeamService.AreEnemies(a: Player, b: Player, teamsEnabled: boolean): boolean
	if a == b then
		return false
	end
	if not teamsEnabled then
		return true
	end
	return a.Team ~= b.Team
end

return TeamService
