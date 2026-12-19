--!strict
--[[
	RoundRules (pure, no Roblox APIs; unit-tested in tests/match.spec.luau)

	Server-controlled end condition for a competitive round, the winner and spawn pad choice.
	Times are plain numbers passed in by the caller, so tests are deterministic.
]]

export type Outcome = "Continue" | "ScoreReached" | "TimeUp" | "NotEnoughPlayers"

local RoundRules = {}

-- scoreToWin / timeLimit <= 0 mean "no limit". Player count is checked first so a round never waits
-- on a missing client.
function RoundRules.Check(
	kills: { [number]: number },
	scoreToWin: number,
	elapsed: number,
	timeLimit: number,
	playerCount: number,
	minPlayers: number
): Outcome
	if playerCount < minPlayers then
		return "NotEnoughPlayers"
	end
	if scoreToWin > 0 then
		for _, n in kills do
			if n >= scoreToWin then
				return "ScoreReached"
			end
		end
	end
	if timeLimit > 0 and elapsed >= timeLimit then
		return "TimeUp"
	end
	return "Continue"
end

-- Highest score; tie = true when two or more share it (no winner). Returns nil when nobody scored.
function RoundRules.Winner(kills: { [number]: number }): (number?, number, boolean)
	local bestId: number? = nil
	local best = 0
	local tie = false
	for id, n in kills do
		if n > best then
			bestId, best, tie = id, n, false
		elseif n == best and n > 0 then
			tie = true
		end
	end
	if tie then
		return nil, best, true
	end
	return bestId, best, false
end

-- Index of the candidate with the largest distance to its nearest threat (ties: lowest index).
-- minDistances[i] = distance from pad i to its nearest living enemy or reserved pad (math.huge = none).
function RoundRules.FarthestIndex(minDistances: { number }): number?
	local bestIndex: number? = nil
	local best = -math.huge
	for i, d in minDistances do
		if d > best then
			bestIndex, best = i, d
		end
	end
	return bestIndex
end

return RoundRules
