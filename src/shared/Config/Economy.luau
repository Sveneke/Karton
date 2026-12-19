--!strict
--[[
	Economy

	Cash per elimination, trickshot bonuses and multipliers.
	ALL VALUES ARE TEMPORARY TEST VALUES (Build 01). Not balanced; tune after playtesting.

	How a payout is built (Shared.Rules.RewardRules):
	  subtotal = Base + every applicable bonus Amount
	  total    = round(subtotal * product of every applicable Multiplier)
]]

local Economy = {
	Base = { Label = "Elimination", Amount = 100 }, -- TEMP

	-- Each entry applies independently and stacks with the others.
	Bonuses = {
		Headshot = { Label = "Headshot", Amount = 50, Multiplier = 1 }, -- TEMP
		-- Validated recent grapple release + shooter still airborne at the kill.
		GrappleRelease = {
			Label = "Grapple release, airborne",
			Amount = 150, -- TEMP
			Multiplier = 2, -- TEMP
			Title = "SPECIAL DELIVERY", -- working joke, easy to replace
		},
	},

	-- How long a grapple release stays credited if you stay in the air. TEMP.
	GrappleReleaseWindow = 3.0,

	-- A pull must last at least this long before its release earns credit (blocks tap spam). TEMP.
	GrappleMinAttachTime = 0.15,

	-- Ideas from the skeleton kept for later builds (not used in Build 01):
	Later = {
		Sliding = { Label = "Slide Kill", Amount = 40, Multiplier = 1.2 },
		Wallrunning = { Label = "Wallrun Kill", Amount = 60, Multiplier = 1.3 },
		LongShot = { Label = "Long Shot", Amount = 50, Multiplier = 1.25, MinDistance = 150 },
		Streak = { MultiplierPerKill = 0.1, MaxMultiplier = 3 },
	},
}

return Economy
