--!strict
-- Deterministic tests for Build 01 reward rules. Run with: lune run tests/rules.spec.luau
-- Covers: duplicate elimination, grounded vs airborne payout, expired grapple credit, round reset.

local RewardRules = require("../src/shared/Rules/RewardRules")
local GrappleCredit = require("../src/shared/Rules/GrappleCredit")
local EliminationLedger = require("../src/shared/Rules/EliminationLedger")
local RoundScores = require("../src/shared/Rules/RoundScores")
local Economy = require("../src/shared/Config/Economy")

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

local function hasLine(result: any, id: string): boolean
	for _, line in result.Lines do
		if line.Id == id then
			return true
		end
	end
	return false
end

local B = Economy.Base.Amount
local H = Economy.Bonuses.Headshot
local G = Economy.Bonuses.GrappleRelease
local WINDOW = Economy.GrappleReleaseWindow
local MIN_ATTACH = Economy.GrappleMinAttachTime

local function facts(over: { [string]: any })
	local f = { LifeId = 1, Headshot = false, Airborne = false, GrappleRelease = false, Practice = true }
	for k, v in over do
		(f :: any)[k] = v
	end
	return f :: any
end

print("Duplicate elimination")
test("one claim per life", function()
	local ledger = EliminationLedger.new()
	eq(EliminationLedger.Claim(ledger, 7), true, "first claim")
	eq(EliminationLedger.Claim(ledger, 7), false, "same-frame second claim")
	eq(EliminationLedger.Claim(ledger, 7), false, "late third claim")
	eq(EliminationLedger.Claim(ledger, 8), true, "next life")
	eq(ledger.count, 2, "count")
end)

print("Grounded vs airborne payout")
test("grounded body-shot kill pays base only", function()
	local r = RewardRules.Compute(facts({}), Economy)
	eq(r.Total, B, "total")
	eq(r.Title, nil, "title")
	eq(hasLine(r, "GrappleRelease"), false, "no grapple line")
end)
test("release credit but grounded pays base only", function()
	local r = RewardRules.Compute(facts({ GrappleRelease = true, Airborne = false }), Economy)
	eq(r.Total, B, "total")
end)
test("airborne without release pays base only", function()
	local r = RewardRules.Compute(facts({ GrappleRelease = false, Airborne = true }), Economy)
	eq(r.Total, B, "total")
end)
test("airborne after release pays grapple bonus once", function()
	local r = RewardRules.Compute(facts({ GrappleRelease = true, Airborne = true }), Economy)
	local expected = math.floor((B + G.Amount) * G.Multiplier + 0.5)
	eq(r.Total, expected, "total")
	eq(r.Title, G.Title, "title")
	local n = 0
	for _, line in r.Lines do
		if line.Id == "GrappleRelease" then
			n += 1
		end
	end
	eq(n, 1, "grapple line count")
end)
test("headshot stacks with grapple bonus", function()
	local r = RewardRules.Compute(facts({ GrappleRelease = true, Airborne = true, Headshot = true }), Economy)
	local expected = math.floor((B + H.Amount + G.Amount) * (H.Multiplier or 1) * G.Multiplier + 0.5)
	eq(r.Total, expected, "total")
	eq(hasLine(r, "Headshot"), true, "headshot line")
end)

print("Grapple credit")
test("release after a real pull is credited inside the window", function()
	local c = GrappleCredit.new()
	GrappleCredit.Attach(c, 10)
	eq(GrappleCredit.Release(c, 11, MIN_ATTACH), true, "credited")
	eq(GrappleCredit.SinceRelease(c, 11 + WINDOW * 0.5, WINDOW) ~= nil, true, "inside window")
end)
test("credit expires after the window", function()
	local c = GrappleCredit.new()
	GrappleCredit.Attach(c, 10)
	GrappleCredit.Release(c, 11, MIN_ATTACH)
	eq(GrappleCredit.SinceRelease(c, 11 + WINDOW + 0.01, WINDOW), nil, "expired")
end)
test("tap release shorter than min attach earns nothing", function()
	local c = GrappleCredit.new()
	GrappleCredit.Attach(c, 10)
	eq(GrappleCredit.Release(c, 10 + MIN_ATTACH * 0.5, MIN_ATTACH), false, "not credited")
	eq(GrappleCredit.SinceRelease(c, 10.1, WINDOW), nil, "no credit")
end)
test("release without validated attach earns nothing", function()
	local c = GrappleCredit.new()
	eq(GrappleCredit.Release(c, 5, MIN_ATTACH), false, "not credited")
end)
test("landing clears credit (no stale bonus)", function()
	local c = GrappleCredit.new()
	GrappleCredit.Attach(c, 10)
	GrappleCredit.Release(c, 11, MIN_ATTACH)
	GrappleCredit.Clear(c) -- landed
	eq(GrappleCredit.SinceRelease(c, 11.2, WINDOW), nil, "cleared")
end)
test("new attach replaces old credit", function()
	local c = GrappleCredit.new()
	GrappleCredit.Attach(c, 10)
	GrappleCredit.Release(c, 11, MIN_ATTACH)
	GrappleCredit.Attach(c, 11.5)
	eq(GrappleCredit.SinceRelease(c, 11.6, WINDOW), nil, "attached again, no release credit")
end)

print("Round reset")
test("reset clears ledger, scores and credit but keeps unique lives payable", function()
	local ledger = EliminationLedger.new()
	local scores = RoundScores.new()
	local c = GrappleCredit.new()
	EliminationLedger.Claim(ledger, 1)
	RoundScores.AddKill(scores, 100)
	RoundScores.AddKill(scores, 100)
	GrappleCredit.Attach(c, 1)
	GrappleCredit.Release(c, 2, MIN_ATTACH)
	local round = scores.round

	EliminationLedger.Reset(ledger)
	RoundScores.Reset(scores)
	GrappleCredit.Clear(c)

	eq(ledger.count, 0, "ledger count")
	eq(RoundScores.Get(scores, 100), 0, "kills")
	eq(scores.round, round + 1, "round number")
	eq(GrappleCredit.SinceRelease(c, 2.1, WINDOW), nil, "credit")
	eq(EliminationLedger.Claim(ledger, 2), true, "new life payable after reset")
end)
test("practice kills never touch competitive scores", function()
	local scores = RoundScores.new()
	local r = RewardRules.Compute(facts({ Practice = true }), Economy)
	eq(r.Practice, true, "practice flag")
	eq(RoundScores.Leader(scores), nil, "no leader")
end)

print(`\n{passed} passed, {failed} failed`)
if failed > 0 then
	error("tests failed")
end
