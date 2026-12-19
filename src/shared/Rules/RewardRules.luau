--!strict
--[[
	RewardRules (pure, no Roblox APIs; unit-tested in tests/)

	Turns one confirmed elimination plus server-verified movement evidence into an itemized payout.
	The caller (match/economy) adds the money and fills in Balance.
]]

export type Facts = {
	LifeId: number,
	Headshot: boolean,
	Airborne: boolean,
	GrappleRelease: boolean,
	Practice: boolean,
}

export type Line = { Id: string, Label: string, Amount: number?, Multiplier: number? }

export type Result = {
	LifeId: number,
	Lines: { Line },
	Total: number,
	Title: string?,
	Practice: boolean,
}

local RewardRules = {}

local function applyBonus(lines: { Line }, id: string, bonus: any, state: { subtotal: number, mult: number })
	table.insert(lines, { Id = id, Label = bonus.Label, Amount = bonus.Amount })
	state.subtotal += bonus.Amount or 0
	local m = bonus.Multiplier
	if m and m ~= 1 then
		table.insert(lines, { Id = id .. "Multiplier", Label = `{bonus.Label} multiplier`, Multiplier = m })
		state.mult *= m
	end
end

function RewardRules.Compute(facts: Facts, economy: any): Result
	local lines: { Line } = {}
	local state = { subtotal = economy.Base.Amount, mult = 1 }
	table.insert(lines, { Id = "Base", Label = economy.Base.Label, Amount = economy.Base.Amount })

	local title: string? = nil
	if facts.Headshot then
		applyBonus(lines, "Headshot", economy.Bonuses.Headshot, state)
	end
	-- Both conditions are required: a credited release AND still airborne at the kill.
	if facts.GrappleRelease and facts.Airborne then
		applyBonus(lines, "GrappleRelease", economy.Bonuses.GrappleRelease, state)
		title = economy.Bonuses.GrappleRelease.Title
	end

	return {
		LifeId = facts.LifeId,
		Lines = lines,
		Total = math.floor(state.subtotal * state.mult + 0.5),
		Title = title,
		Practice = facts.Practice,
	}
end

return RewardRules
