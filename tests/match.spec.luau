--!strict
-- Deterministic tests for Build 01 match flow rules. Run with: lune run tests/match.spec.luau

local RoundRules = require("../src/shared/Rules/RoundRules")
local RoundScores = require("../src/shared/Rules/RoundScores")
local EliminationLedger = require("../src/shared/Rules/EliminationLedger")

local passed, failed = 0, 0

local function test(name: string, fn: () -> ())
	local ok, err = pcall(fn)
	if ok then
		passed += 1
		print(`  ok   {name}`)
	else
		failed += 1
		print(`  FAIL {name}: {err}`)
	end
end

local function eq(actual: any, expected: any, what: string)
	if actual ~= expected then
		error(`{what}: expected {tostring(expected)}, got {tostring(actual)}`, 2)
	end
end

print("match.spec")

test("round continues below score and time", function()
	eq(RoundRules.Check({ [1] = 3, [2] = 9 }, 10, 100, 180, 2, 2), "Continue", "outcome")
end)

test("score reached ends the round", function()
	eq(RoundRules.Check({ [1] = 10 }, 10, 5, 180, 2, 2), "ScoreReached", "outcome")
end)

test("time limit ends the round", function()
	eq(RoundRules.Check({}, 10, 180, 180, 2, 2), "TimeUp", "outcome")
end)

test("a player leaving beats every other condition", function()
	eq(RoundRules.Check({ [1] = 10 }, 10, 999, 180, 1, 2), "NotEnoughPlayers", "outcome")
end)

test("zero limits never end practice", function()
	eq(RoundRules.Check({ [1] = 99 }, 0, 9999, 0, 1, 1), "Continue", "outcome")
end)

test("winner and tie", function()
	local id, score, tie = RoundRules.Winner({ [7] = 4, [8] = 2 })
	eq(id, 7, "winner")
	eq(score, 4, "score")
	eq(tie, false, "tie")
	id, score, tie = RoundRules.Winner({ [7] = 4, [8] = 4 })
	eq(id, nil, "tie winner")
	eq(tie, true, "tie flag")
	id = RoundRules.Winner({})
	eq(id, nil, "nobody scored")
end)

test("farthest pad wins, ties go to the first", function()
	eq(RoundRules.FarthestIndex({ 10, 50, 20 }), 2, "farthest")
	eq(RoundRules.FarthestIndex({ math.huge, math.huge }), 1, "no threats")
	eq(RoundRules.FarthestIndex({}), nil, "no pads")
end)

test("two consecutive rounds leave no stale scores or claims", function()
	local scores = RoundScores.new()
	local ledger = EliminationLedger.new()
	eq(EliminationLedger.Claim(ledger, 41), true, "first claim")
	eq(EliminationLedger.Claim(ledger, 41), false, "duplicate claim")
	RoundScores.AddKill(scores, 1)
	-- round reset (MatchService order: ledgers, then scores)
	EliminationLedger.Reset(ledger)
	RoundScores.Reset(scores)
	eq(RoundScores.Get(scores, 1), 0, "kills after reset")
	eq(RoundRules.Check(scores.kills, 1, 0, 180, 2, 2), "Continue", "fresh round")
	RoundScores.AddKill(scores, 2)
	eq(RoundRules.Check(scores.kills, 1, 0, 180, 2, 2), "ScoreReached", "second round ends on its own kills")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error("match.spec failed")
end
