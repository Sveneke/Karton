--!strict
--[[
	Movement tuning (owner: karton-movement). Read by MovementController (client) and MovementService
	(server validation).

	EVERY VALUE HERE IS TEMP: a provisional Build 01 test value, not a design decision. Tune after
	playtesting. Units: studs, seconds, studs/s, studs/s^2, degrees.

	The arena is laid out against SprintSpeed 30, JumpPower 50 (~6.4 stud jump with default gravity),
	wallrun up to 1.6 s and grapple MaxRange 150 / PullSpeed 90. Tell karton-world if those change.
]]

local Movement = {
	WalkSpeed = 20, -- TEMP
	SprintSpeed = 30, -- TEMP
	JumpPower = 50, -- TEMP (~6.4 studs high at workspace.Gravity 196.2)

	-- Speed above the current base speed (walk/sprint) bleeds off at these rates (studs/s^2).
	Momentum = {
		GroundDecel = 60, -- TEMP landing with grapple speed: back to sprint speed in well under a second
		AirDecel = 6, -- TEMP carried speed lost per second in the air (keeps release arcs long)
		AirTurnRate = 3.0, -- TEMP radians/s the air heading can turn toward WASD while carrying speed
		AirBrakeDecel = 40, -- TEMP holding the opposite direction in the air brakes this hard
		MaxCarriedSpeed = 110, -- TEMP hard cap on any carried horizontal speed
	},

	Slide = {
		Enabled = true,
		MinSpeedToSlide = 22, -- TEMP horizontal speed needed to start (sprint gets you there)
		InitialBoost = 12, -- TEMP extra speed added on slide start
		Friction = 18, -- TEMP speed lost per second while sliding
		Duration = 1.0, -- TEMP slide length before it settles into a crouch / stand
		Cooldown = 0.4, -- TEMP between slides
		SteerRate = 1.2, -- TEMP radians/s the slide direction turns toward WASD
		CrouchSpeed = 10, -- TEMP speed while kept crouched under something low after a slide
		BufferTime = 0.3, -- TEMP pressing slide this long before landing starts a slide on landing
		LowHipHeight = 0.6, -- TEMP Humanoid.HipHeight while low (R15 root then spans ~0.6..2.6 studs)
		StandClearance = 5.2, -- TEMP free height above the feet needed to stand up again
	},

	Wallrun = {
		Enabled = true,
		MaxDuration = 1.6, -- TEMP
		GravityScale = 0.25, -- TEMP fraction of gravity felt while wallrunning
		DetectDistance = 3, -- TEMP from the root's side surface to the wall
		MinSpeed = 14, -- TEMP horizontal speed along the wall needed to start / keep running
		MinHeight = 1.5, -- TEMP feet must be at least this high above the floor to start
		EntryMaxRise = 8, -- TEMP vertical speed is clamped into [EntryMinRise, EntryMaxRise] on entry
		EntryMinRise = -2, -- TEMP
		StickBias = 0.2, -- TEMP how much the Move direction leans into the wall to stay attached
		AwayInputDot = 0.6, -- TEMP pushing away from the wall harder than this detaches
		MaxPerAirtime = 3, -- TEMP wallruns allowed before touching the ground again
		WallJumpUpSpeed = 45, -- TEMP vertical speed of a wall jump
		WallJumpAwaySpeed = 32, -- TEMP speed straight away from the wall
		WallJumpCoyoteTime = 0.12, -- TEMP a jump this soon after leaving a wall still wall-jumps
	},

	Grapple = {
		Enabled = true,
		MaxRange = 150, -- TEMP studs from the root to the anchor
		AimConeDegrees = 15, -- TEMP anchor must be within this angle of the reticle
		PullSpeed = 90, -- TEMP
		PullAccel = 220, -- TEMP studs/s^2 the pull may use to reach its target velocity (gravity on top)
		SteerSpeed = 30, -- TEMP how much WASD (camera-relative) bends the pull velocity
		MaxPullSpeedFactor = 1.15, -- TEMP cap on |pull + steer| as a multiple of PullSpeed
		ArriveDistance = 8, -- TEMP inside this distance the pull eases off instead of jittering
		MaxPullTime = 2.5, -- TEMP the pull ends on its own after this long
		BreakSlack = 10, -- TEMP the line breaks beyond MaxRange + this
		LineBlockGrace = 0.15, -- TEMP the line may be blocked this long before it breaks
		DeployTime = 0.12, -- TEMP arm swing before the claw attaches
		RetractTime = 0.2, -- TEMP arm retract after any end
		Cooldown = 0.8, -- TEMP release cooldown: no new grapple until this long after a release
		-- Server validation (MovementService)
		ServerRangeTolerance = 12, -- TEMP extra studs allowed for latency
		ServerPointTolerance = 4, -- TEMP point may be this far outside the anchor's bounding radius
		ServerCooldownTolerance = 0.2, -- TEMP the server accepts an attach this much before cooldown ends
	},

	-- Client -> server MovementState reports (cosmetic replication only).
	StateSendInterval = 0.1, -- TEMP <= 10 per second
}

return Movement
