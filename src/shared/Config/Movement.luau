--!strict
-- Movement tuning. Every number here is a placeholder until playtesting.

local Movement = {
	WalkSpeed = 20,
	SprintSpeed = 30,
	JumpPower = 50,

	Slide = {
		Enabled = true,
		MinSpeedToSlide = 22,
		InitialBoost = 12, -- extra speed added on slide start
		Friction = 18, -- speed lost per second
		Duration = 1.0,
		Cooldown = 0.4,
	},

	Wallrun = {
		Enabled = true,
		MaxDuration = 1.6,
		GravityScale = 0.25,
		WallJumpForce = 55,
		DetectDistance = 3,
	},

	Grapple = {
		Enabled = true,
		MaxRange = 150,
		PullSpeed = 90,
		Cooldown = 3,
	},
}

return Movement
