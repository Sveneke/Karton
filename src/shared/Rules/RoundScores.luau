--!strict
--[[
	RoundScores (pure, no Roblox APIs; unit-tested in tests/)

	Competitive scores for the current round, kept apart from practice. Keys are player UserIds.
	Practice eliminations must never call AddKill.
]]

export type Scores = { kills: { [number]: number }, round: number }

local RoundScores = {}

function RoundScores.new(): Scores
	return { kills = {}, round = 0 }
end

function RoundScores.AddKill(s: Scores, userId: number): number
	local n = (s.kills[userId] or 0) + 1
	s.kills[userId] = n
	return n
end

function RoundScores.Get(s: Scores, userId: number): number
	return s.kills[userId] or 0
end

function RoundScores.Leader(s: Scores): (number?, number)
	local bestId, best = nil, 0
	for id, n in s.kills do
		if n > best then
			bestId, best = id, n
		end
	end
	return bestId, best
end

-- New round: clear kills, bump the round number.
function RoundScores.Reset(s: Scores)
	table.clear(s.kills)
	s.round += 1
end

function RoundScores.Remove(s: Scores, userId: number)
	s.kills[userId] = nil
end

return RoundScores
