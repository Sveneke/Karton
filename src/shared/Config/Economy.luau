--!strict
-- Money, trickshots and stacking multipliers. Placeholder values until playtesting.

local Economy = {
	KillReward = 100,
	HeadshotBonus = 50,

	-- Trickshot conditions are checked on the server when a kill is confirmed.
	-- Each one that applies adds its bonus and multiplies the total.
	Trickshots = {
		Airborne = { DisplayName = "Airshot", Bonus = 50, Multiplier = 1.25 },
		Sliding = { DisplayName = "Slide Kill", Bonus = 40, Multiplier = 1.2 },
		Wallrunning = { DisplayName = "Wallrun Kill", Bonus = 60, Multiplier = 1.3 },
		Grappling = { DisplayName = "Grapple Kill", Bonus = 60, Multiplier = 1.3 },
		LongShot = { DisplayName = "Long Shot", Bonus = 50, Multiplier = 1.25, MinDistance = 150 },
	},

	Streak = {
		MultiplierPerKill = 0.1,
		MaxMultiplier = 3,
	},
}

return Economy
