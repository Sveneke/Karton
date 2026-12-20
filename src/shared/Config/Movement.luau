--!strict
--[[
	Movement tuning (owner: karton-movement). Read by MovementController (client) and MovementService
	(server validation; MovementService also writes Workspace.Gravity = Movement.Gravity once at Start).

	EVERY VALUE HERE IS TEMP: a provisional test value, not a design decision. Tune after playtesting.
	Units: studs, seconds, studs/s, studs/s^2, degrees.

	The arena is laid out against SprintSpeed 30, a ~6.4 stud jump, wallrun up to 1.6 s with ~49 studs/s^2
	of sag, and grapple MaxRange 150 / PullSpeed 90. Tell karton-world if those change.

	Build 02 baseline (Build 01 value -> Build 02 value). All TEMP. Reason: Sven's playtest, falling felt
	too fast and gravity too strong, the grapple-release trickshot was hard to pull off.
	  Workspace.Gravity           196.2 (Roblox default) -> Gravity 140
	  JumpPower                   50 (6.37 stud jump at 196.2) -> derived from JumpHeight 6.37 (~42.2 at 140)
	  Wallrun.WallJumpUpSpeed     45 (5.16 studs at 196.2) -> derived from WallJumpHeight 5.16 (~38.0 at 140)
	  Wallrun.GravityScale        0.25 (49.05 studs/s^2 sag) -> 0.35 (49 studs/s^2 sag at 140, same wall path)
	  Slide.StandClearance        5.2 fixed -> 5.2 minimum; the real value is measured from the standing
	                              character at setup (feet to head top + StandMargin), see Slide below
	  step dt cap                 0.1 (hard-coded) -> MaxStepDt 0.2 (rates stay correct down to 5 FPS)
	  ground turning at carried speed: instant -> Momentum.GroundTurnRate 10 rad/s (no WASD = keep heading
	                              and bleed speed instead of stopping dead on landing)
	  New (no Build 01 value): Fall.TerminalSpeed 75 / Fall.DragStartSpeed 50 / Fall.MaxDragFactor 1.5,
	  Grapple.ReleaseFloat* (0.6 s, gravity x0.4 easing back to x1), Grapple.ArriveFrames 2,
	  Grapple.ArriveBrakeFactor 0.8 (pull brakes from ~23 studs out instead of overshooting the anchor),
	  Jump.BufferTime 0.12, Jump.CoyoteTime 0.1, Momentum.GroundBrakeDecel 90, Momentum.BumpGrace 0.15,
	  Slide.StandMargin 0.25.

	Build 02 movement overhaul (Build 02 value -> overhaul value). All TEMP. Reason: Sven's playtest, the
	slide "triggers but doesn't go into a slide" (the controller trusted Humanoid.FloorMaterial, the HipHeight
	drop read as airborne and ended the slide at once) and the Humanoid fought the carried speed.
	  Ground check            Humanoid FloorMaterial/state -> own spherecast (Ground.*), 0.08 s ungrounded grace
	  Horizontal mover        Humanoid WalkSpeed + Move -> one planar LinearVelocity (Mover.*) driven by an
	                          accel/friction model; the Humanoid only gets matching WalkSpeed/Move (animation)
	  ground accel / stop     instant (Humanoid) -> Momentum.GroundAccel 200 / Momentum.GroundFriction 160
	  air control             instant up to walk/sprint speed (Humanoid) -> Momentum.AirAccel 80
	                          (Momentum.AirFriction 0: no drag below base speed in the air)
	  Slide.MinSpeedToSlide   22 -> 10 (a run at walk speed slides too, with Slide.RunBoost 8)
	  Slide.FullBoostSpeed    new 22 (from here the full InitialBoost 12 applies, as before)
	  Slide.SteerRate         1.2 -> 1.5
	  Slide.SlopeGravityScale new 1 (slides speed up downhill, slow uphill)
	  Slide.StanceDropSpeed   new 20 (the root drops into the low stance instead of free-falling)
	  Wallrun.StickBias 0.2 (Move lean) -> Wallrun.StickSpeed 2.5 studs/s into the wall
	  Momentum.BumpGrace 0.15 -> removed (bumps come from Mover.ReconcileTolerance)
	Unchanged: Gravity, JumpHeight, WallJumpHeight, SprintSpeed, WalkSpeed, wallrun timing, grapple values.
]]

local Movement = {
	-- Workspace.Gravity for the match (set by MovementService). TEMP. Roblox default is 196.2.
	Gravity = 140,

	WalkSpeed = 20, -- TEMP
	SprintSpeed = 30, -- TEMP
	-- Jump height is kept from Build 01 (arena reachability). The jump speed is derived from the current
	-- Workspace.Gravity: speed = sqrt(2 * gravity * height). See Movement.LaunchSpeed.
	JumpHeight = 6.37, -- TEMP studs (Build 01: JumpPower 50 at gravity 196.2)

	-- Largest dt (s) a single movement step integrates. Rates times dt stay exact down to 1 / MaxStepDt FPS.
	MaxStepDt = 0.2, -- TEMP (Build 01: 0.1)

	Jump = {
		BufferTime = 0.12, -- TEMP a jump pressed this long before landing jumps on landing
		CoyoteTime = 0.1, -- TEMP a jump pressed this long after walking off a ledge still jumps
	},

	-- Falling. A smooth vertical drag force (physics, not a per-frame clamp) caps the fall speed.
	Fall = {
		TerminalSpeed = 75, -- TEMP studs/s max fall speed (Build 01: none, ~140 from the anchor height)
		DragStartSpeed = 50, -- TEMP drag ramps in from this fall speed (keeps short drops untouched)
		MaxDragFactor = 1.5, -- TEMP above terminal the drag may exceed gravity this much to slow back down
	},

	-- Speed above the current base speed (walk/sprint) bleeds off at these rates (studs/s^2).
	Momentum = {
		GroundAccel = 200, -- TEMP toward the WASD velocity at or below walk/sprint speed (0 -> 30 in 0.15 s)
		GroundFriction = 160, -- TEMP stopping without WASD at or below walk/sprint speed (30 -> 0 in 0.19 s)
		GroundDecel = 60, -- TEMP landing with grapple speed: back to sprint speed in well under a second
		GroundTurnRate = 10, -- TEMP radians/s the ground heading turns toward WASD while carrying speed
		GroundBrakeDecel = 90, -- TEMP holding the opposite direction on the ground while carrying speed
		AirAccel = 80, -- TEMP air control toward the WASD velocity at or below walk/sprint speed
		AirFriction = 0, -- TEMP drag without WASD in the air at or below walk/sprint speed
		AirDecel = 6, -- TEMP carried speed lost per second in the air (keeps release arcs long)
		AirTurnRate = 3.0, -- TEMP radians/s the air heading can turn toward WASD while carrying speed
		AirBrakeDecel = 40, -- TEMP holding the opposite direction in the air brakes this hard
		MaxCarriedSpeed = 110, -- TEMP hard cap on any carried horizontal speed
	},

	-- Own ground check: a spherecast down from the root against solid, non-character, non-Cosmetic parts.
	Ground = {
		ProbeRadius = 0.45, -- TEMP sphere radius (studs), at most 45% of the root's smaller width
		SnapTolerance = 0.6, -- TEMP feet up to this far above the floor still count as standing
		ProbeExtra = 1.0, -- TEMP the cast reaches this far past the tolerance (debug gap readout)
		UngroundedGrace = 0.08, -- TEMP lost contact this long before leaving a ground state (steps, bumps)
		LeaveRiseSpeed = 8, -- TEMP rising faster than this leaves the ground at once (jumps, ramp launches)
		RisingGap = 0.2, -- TEMP ... once the feet are this far off the floor
		JumpHold = 0.15, -- TEMP after a jump, floor contacts are ignored this long while still rising
		MaxSlopeDeg = 55, -- TEMP steeper floors are not ground
		HipDropWindow = 0.35, -- TEMP after lowering HipHeight the tolerance includes the drop this long
	},

	-- The one horizontal mover (a planar LinearVelocity on the root). Vertical stays with physics.
	Mover = {
		MaxAccel = 400, -- TEMP studs/s^2 force limit (times mass): follows the model, still yields to walls
		ReconcileTolerance = 4, -- TEMP studs/s behind the expected velocity counts as a bump (adopt actual)
	},

	Slide = {
		Enabled = true,
		MinSpeedToSlide = 10, -- TEMP horizontal speed needed to start (a run at walk speed is enough)
		FullBoostSpeed = 22, -- TEMP from this entry speed the full InitialBoost applies (sprint gets you there)
		InitialBoost = 12, -- TEMP extra speed added on slide start from a sprint
		RunBoost = 8, -- TEMP extra speed added on slide start below FullBoostSpeed
		Friction = 18, -- TEMP speed lost per second while sliding
		Duration = 1.0, -- TEMP slide length before it settles into a crouch / stand
		Cooldown = 0.4, -- TEMP between slides
		SteerRate = 1.5, -- TEMP radians/s the slide direction turns toward WASD
		SlopeGravityScale = 1, -- TEMP share of the slope's gravity that speeds up / slows the slide
		CrouchSpeed = 10, -- TEMP speed while kept crouched under something low after a slide
		BufferTime = 0.3, -- TEMP pressing slide this long before landing starts a slide on landing
		LowHipHeight = 0.6, -- TEMP Humanoid.HipHeight while low (R15 root then spans ~0.6..2.7 studs)
		StandClearance = 5.2, -- TEMP minimum free height above the feet needed to stand up again
		StandMargin = 0.25, -- TEMP added to the measured standing height (feet to head top)
		StanceDropSpeed = 20, -- TEMP downward speed given on slide start so the root settles low quickly
	},

	Wallrun = {
		Enabled = true,
		MaxDuration = 1.6, -- TEMP
		GravityScale = 0.35, -- TEMP fraction of Workspace.Gravity felt while wallrunning (0.35 x 140 = 49)
		DetectDistance = 3, -- TEMP from the root's side surface to the wall
		MinSpeed = 14, -- TEMP horizontal speed along the wall needed to start / keep running
		MinHeight = 1.5, -- TEMP feet must be at least this high above the floor to start
		EntryMaxRise = 8, -- TEMP vertical speed is clamped into [EntryMinRise, EntryMaxRise] on entry
		EntryMinRise = -2, -- TEMP
		StickSpeed = 2.5, -- TEMP studs/s the mover pushes into the wall to stay attached
		AwayInputDot = 0.6, -- TEMP pushing away from the wall harder than this detaches
		MaxPerAirtime = 3, -- TEMP wallruns allowed before touching the ground again
		WallJumpHeight = 5.16, -- TEMP studs; vertical speed derived from gravity (Build 01: 45 at 196.2)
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
		ArriveFrames = 2, -- TEMP the ease distance is at least this many frames of travel (low FPS)
		-- Braking toward the anchor uses this fraction of PullAccel: full speed until ~23 studs out, then a
		-- smooth stop with no overshoot. 0 = off (Build 01: full speed until ArriveDistance, then overshoot).
		ArriveBrakeFactor = 0.8, -- TEMP
		MaxPullTime = 2.5, -- TEMP the pull ends on its own after this long
		BreakSlack = 10, -- TEMP the line breaks beyond MaxRange + this
		LineBlockGrace = 0.15, -- TEMP the line may be blocked this long before it breaks
		DeployTime = 0.12, -- TEMP arm swing before the claw attaches
		RetractTime = 0.2, -- TEMP arm retract after any end
		Cooldown = 0.8, -- TEMP release cooldown: no new grapple until this long after a release
		-- Release float: after a real pull ends in the air (released, timed out or anchor lost), gravity is
		-- reduced for a moment so the player can aim. Eases back to full gravity over the window.
		-- Ends early on landing, wallrun, a new attach, death, fall recovery or respawn.
		ReleaseFloatTime = 0.6, -- TEMP seconds
		ReleaseFloatGravityScale = 0.4, -- TEMP gravity fraction at the start of the window
		ReleaseFloatMaxRise = 15, -- TEMP no float while rising faster than this (no extra height)
		ReleaseFloatMinPull = 0.2, -- TEMP the pull must have lasted this long to earn the float
		-- Server validation (MovementService)
		ServerRangeTolerance = 12, -- TEMP extra studs allowed for latency
		ServerPointTolerance = 4, -- TEMP point may be this far outside the anchor's bounding radius
		ServerCooldownTolerance = 0.2, -- TEMP the server accepts an attach this much before cooldown ends
	},

	-- Client -> server MovementState reports (cosmetic replication only).
	StateSendInterval = 0.1, -- TEMP <= 10 per second
}

-- Vertical launch speed that reaches `height` studs under `gravity` (studs/s^2).
function Movement.LaunchSpeed(height: number, gravity: number): number
	return math.sqrt(2 * math.max(gravity, 0) * math.max(height, 0))
end

return Movement
