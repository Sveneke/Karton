--!strict
--[[
	EliminationLedger (pure, no Roblox APIs; unit-tested in tests/)

	Guarantees one elimination (and therefore one payout) per victim life.
	LifeIds are unique across the server session, so the ledger only needs clearing to bound memory
	(on round reset). Claim returns true exactly once per LifeId.
]]

export type Ledger = { claimed: { [number]: boolean }, count: number }

local EliminationLedger = {}

function EliminationLedger.new(): Ledger
	return { claimed = {}, count = 0 }
end

function EliminationLedger.Claim(ledger: Ledger, lifeId: number): boolean
	if ledger.claimed[lifeId] then
		return false
	end
	ledger.claimed[lifeId] = true
	ledger.count += 1
	return true
end

function EliminationLedger.IsClaimed(ledger: Ledger, lifeId: number): boolean
	return ledger.claimed[lifeId] == true
end

function EliminationLedger.Reset(ledger: Ledger)
	table.clear(ledger.claimed)
	ledger.count = 0
end

return EliminationLedger
