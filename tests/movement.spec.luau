--!strict
-- Movement math tests and an offline multi-FPS sim. Run with: lune run tests/movement.spec.luau
-- Covers: accel / friction / momentum integration, slide speed curve, ground-check tolerance and grace,
-- mover reconciliation, jump heights, fall drag, and a sim of MovementController's ground / slide / air
-- logic at 60 / 30 / 15 / 10 FPS on a 240 Hz toy physics world.

local MovementMath = require("../src/shared/Rules/MovementMath")
local Movement = require("../src/shared/Config/Movement")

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

local function near(actual: number, expected: number, tol: number, what: string)
	if math.abs(actual - expected) > tol then
		error(`{what}: expected {expected} +- {tol}, got {actual}`, 2)
	end
end

local function check(cond: boolean, what: string)
	if not cond then
		error(what, 2)
	end
end

local G = Movement.Gravity
local hypot = MovementMath.Hypot

------------------------------------------------------------------------------------------------------
print("Planar model")

local function runPlanar(vx: number, vz: number, wx: number, wz: number, p: any, total: number, fps: number)
	local dt = 1 / fps
	local t = 0
	while t < total - 1e-9 do
		local h = math.min(dt, total - t)
		vx, vz = MovementMath.StepPlanar(vx, vz, wx, wz, p, h)
		t += h
	end
	return vx, vz
end

test("ground accel reaches sprint speed in Speed / GroundAccel", function()
	local p = MovementMath.GroundParams(Movement, true, false)
	local tReach = Movement.SprintSpeed / Movement.Momentum.GroundAccel
	local vx = runPlanar(0, 0, 1, 0, p, tReach * 0.5, 60)
	near(vx, Movement.SprintSpeed * 0.5, 0.01, "half way")
	vx = runPlanar(0, 0, 1, 0, p, tReach + 0.05, 60)
	near(vx, Movement.SprintSpeed, 1e-6, "at sprint speed")
end)

test("friction stops without input, no overshoot", function()
	local p = MovementMath.GroundParams(Movement, false, false)
	local vx, vz = runPlanar(Movement.WalkSpeed, 0, 0, 0, p, 1, 10)
	near(vx, 0, 1e-9, "stopped x")
	near(vz, 0, 1e-9, "stopped z")
end)

test("carried speed bleeds at GroundDecel, never below the input speed", function()
	local p = MovementMath.GroundParams(Movement, true, false)
	local vx = runPlanar(60, 0, 1, 0, p, 0.25, 60)
	near(vx, 60 - Movement.Momentum.GroundDecel * 0.25, 0.01, "after 0.25 s")
	vx = runPlanar(60, 0, 1, 0, p, 3, 60)
	near(vx, Movement.SprintSpeed, 1e-6, "settles at sprint speed")
end)

test("carried speed turns toward WASD without losing more than the decel", function()
	local p = MovementMath.GroundParams(Movement, true, false)
	local vx, vz = runPlanar(60, 0, 0, -1, p, 0.2, 60) -- input 90 degrees left
	near(hypot(vx, vz), 60 - Movement.Momentum.GroundDecel * 0.2, 0.01, "speed")
	check(vz < -40, `heading turned (vz {vz})`)
end)

test("opposite input brakes at BrakeDecel then reverses", function()
	local p = MovementMath.GroundParams(Movement, true, false)
	local vx = runPlanar(60, 0, -1, 0, p, 0.1, 60)
	near(vx, 60 - Movement.Momentum.GroundBrakeDecel * 0.1, 0.01, "braking")
	vx = runPlanar(60, 0, -1, 0, p, 2, 60)
	near(vx, -Movement.SprintSpeed, 1e-6, "reversed to sprint")
end)

test("air keeps release speed, bleeds AirDecel, low control", function()
	local p = MovementMath.AirParams(Movement, false)
	local vx = runPlanar(90, 0, 0, 0, p, 1, 60)
	near(vx, 90 - Movement.Momentum.AirDecel, 0.01, "no input")
	local sx, sz = runPlanar(0, 0, 1, 0, p, 0.1, 60)
	near(hypot(sx, sz), Movement.Momentum.AirAccel * 0.1, 0.01, "air accel from rest")
end)

test("planar step is frame-rate independent (60 vs 10 FPS)", function()
	local p = MovementMath.GroundParams(Movement, true, false)
	for _, start in { { 0, 0 }, { 70, 10 }, { -20, 25 } } do
		local ax, az = runPlanar(start[1], start[2], 0.6, -0.8, p, 0.7, 60)
		local bx, bz = runPlanar(start[1], start[2], 0.6, -0.8, p, 0.7, 10)
		near(ax, bx, 1e-6, "x")
		near(az, bz, 1e-6, "z")
	end
end)

test("speed never exceeds MaxCarriedSpeed", function()
	local p = MovementMath.AirParams(Movement, true)
	local vx = runPlanar(500, 0, 1, 0, p, 0.01, 60)
	check(vx <= Movement.Momentum.MaxCarriedSpeed + 1e-6, `capped ({vx})`)
end)

------------------------------------------------------------------------------------------------------
print("Slide")

local S = Movement.Slide
local MAXC = Movement.Momentum.MaxCarriedSpeed

test("sprint slide gets the full boost, a walk-speed run a smaller one, standing none", function()
	near(
		MovementMath.SlideEntrySpeed(Movement.SprintSpeed, S, MAXC) :: number,
		30 + S.InitialBoost,
		1e-9,
		"sprint"
	)
	near(MovementMath.SlideEntrySpeed(Movement.WalkSpeed, S, MAXC) :: number, 20 + S.RunBoost, 1e-9, "walk")
	check(MovementMath.SlideEntrySpeed(2, S, MAXC) == nil, "standing still does not slide")
end)

test("slide speed curve: linear friction, floor at CrouchSpeed, same at 10 and 60 FPS", function()
	local function run(fps: number): number
		local s, dx, dz = 42, 1, 0
		local dt = 1 / fps
		for _ = 1, math.floor(S.Duration * fps + 0.5) do
			s, dx, dz = MovementMath.StepSlide(s, dx, dz, 0, 0, 0, S, MAXC, dt)
		end
		return s
	end
	near(run(60), 42 - S.Friction * S.Duration, 1e-6, "60 FPS")
	near(run(10), run(60), 1e-6, "10 vs 60 FPS")
	local s = MovementMath.StepSlide(12, 1, 0, 0, 0, 0, S, MAXC, 1)
	near(s, S.CrouchSpeed, 1e-9, "floor")
end)

test("slope: downhill speeds the slide up, uphill slows it", function()
	local ang = math.rad(20)
	-- Floor normal tilted toward +X: downhill is +X.
	local nx, ny = math.sin(ang), math.cos(ang)
	local down = MovementMath.SlopeAccel(nx, ny, 0, 1, 0, G)
	local up = MovementMath.SlopeAccel(nx, ny, 0, -1, 0, G)
	near(down, G * math.sin(ang) * math.cos(ang), 1e-9, "downhill accel")
	near(up, -down, 1e-9, "uphill")
	near(MovementMath.SlopeAccel(0, 1, 0, 1, 0, G), 0, 1e-12, "flat")
end)

test("slide steering is limited to SteerRate", function()
	local _, dx, dz = MovementMath.StepSlide(40, 1, 0, 0, -1, 0, S, MAXC, 0.1)
	near(math.atan2(-dz, dx), S.SteerRate * 0.1, 1e-6, "turned angle")
end)

------------------------------------------------------------------------------------------------------
print("Ground check")

local GC = Movement.Ground

test("feet gap and tolerance", function()
	near(MovementMath.FeetGap(3, 1, 2, 0), 0, 1e-12, "standing")
	-- HipHeight just dropped 2 -> 0.6 and the root has not fallen yet: gap 1.4
	local gap = MovementMath.FeetGap(3, 1, 0.6, 0)
	near(gap, 1.4, 1e-12, "after hip drop")
	check(
		not MovementMath.IsGroundContact(gap, 1, GC.SnapTolerance, GC.MaxSlopeDeg, 0, GC),
		"no drop allowance"
	)
	local tol = MovementMath.GroundTolerance(GC.SnapTolerance, 1.4)
	check(
		MovementMath.IsGroundContact(gap, 1, tol, GC.MaxSlopeDeg, -20, GC),
		"drop allowance keeps the ground"
	)
end)

test("steep floors and fast rises are not ground", function()
	check(not MovementMath.IsGroundContact(0, math.cos(math.rad(70)), 0.6, GC.MaxSlopeDeg, 0, GC), "70 deg")
	check(MovementMath.IsGroundContact(0, math.cos(math.rad(30)), 0.6, GC.MaxSlopeDeg, 0, GC), "30 deg")
	check(not MovementMath.IsGroundContact(0.4, 1, 0.6, GC.MaxSlopeDeg, 40, GC), "jump take-off")
	check(MovementMath.IsGroundContact(0.0, 1, 0.6, GC.MaxSlopeDeg, 15, GC), "running up a ramp")
end)

test("ungrounded grace: a short loss of contact stays grounded, a long one does not", function()
	local f = MovementMath.NewGroundFilter()
	check(MovementMath.UpdateGroundFilter(f, true, 0, 0, GC), "start")
	check(MovementMath.UpdateGroundFilter(f, false, -5, 0.01, GC), "bump at 0.01")
	check(MovementMath.UpdateGroundFilter(f, false, -5, 0.01 + GC.UngroundedGrace * 0.9, GC), "inside grace")
	check(MovementMath.UpdateGroundFilter(f, true, 0, 0.08, GC), "contact again")
	check(MovementMath.UpdateGroundFilter(f, false, -5, 0.1, GC), "lost again")
	check(
		not MovementMath.UpdateGroundFilter(f, false, -5, 0.1 + GC.UngroundedGrace + 1e-6, GC),
		"grace over"
	)
	near(f.leftAt, 0.1, 1e-9, "left the ground when contact was lost, not when the grace ran out")
	check(MovementMath.UpdateGroundFilter(f, true, -5, 0.3, GC), "landing is immediate")
end)

test("jumps leave at once and ignore the floor while rising", function()
	local f = MovementMath.NewGroundFilter()
	MovementMath.ForceAir(f, 1, GC.JumpHold)
	check(not MovementMath.UpdateGroundFilter(f, true, 42, 1.01, GC), "raw contact right after the jump")
	local g = MovementMath.NewGroundFilter()
	check(not MovementMath.UpdateGroundFilter(g, false, 30, 0.5, GC), "fast rise leaves without grace")
end)

------------------------------------------------------------------------------------------------------
print("Reconcile")

test("normal lag is not a bump, a wall is", function()
	local A = Movement.Mover.MaxAccel
	local tol = Movement.Mover.ReconcileTolerance
	-- Target jumped 0 -> 42 (slide boost); after 1/60 s the root is part way there.
	local partial = math.min(42, A / 60)
	local _, _, b1 = MovementMath.Reconcile(42, 0, partial, 0, 0, 0, 42, 0, A, 1 / 60, tol)
	check(not b1, "lag after a boost")
	local x, _, b2 = MovementMath.Reconcile(42, 0, 0, 0, 42, 0, 42, 0, A, 1 / 60, tol)
	check(b2 and x == 0, "stopped by a wall")
	local _, z, b3 = MovementMath.Reconcile(40, 0, 0, 0, 30, 30, 30, 30, A, 1 / 60, tol)
	check(b3 and z == 0, "glancing hit keeps the real velocity")
end)

------------------------------------------------------------------------------------------------------
print("Vertical")

-- 240 Hz semi-implicit Euler (Roblox physics), lift sampled once per frame like the controller.
local function apex(v0: number, fps: number): number
	local y, vy, best = 0, v0, 0
	local h = 1 / 240
	local per = math.max(1, math.floor(240 / fps + 0.5))
	while vy > 0 or y > 0 do
		for _ = 1, per do
			vy -= G * h
			y += vy * h
			best = math.max(best, y)
		end
		if y < 0 then
			break
		end
	end
	return best
end

test("jump and wall-jump heights match the config at 10..60 FPS", function()
	for _, fps in { 60, 30, 15, 10 } do
		near(
			apex(Movement.LaunchSpeed(Movement.JumpHeight, G), fps),
			Movement.JumpHeight,
			0.15,
			`jump {fps} FPS`
		)
		near(
			apex(Movement.LaunchSpeed(Movement.Wallrun.WallJumpHeight, G), fps),
			Movement.Wallrun.WallJumpHeight,
			0.15,
			`wall jump {fps} FPS`
		)
	end
end)

local function fallTo(fps: number, seconds: number, floatTime: number): number
	local vy = 0
	local h = 1 / 240
	local per = math.floor(240 / fps + 0.5)
	local t = 0
	while t < seconds - 1e-9 do
		local floatLeft = floatTime - t
		local scale =
			MovementMath.GravityScale(false, floatLeft, vy, Movement.Wallrun.GravityScale, Movement.Grapple)
		local lift = MovementMath.LiftAccel(G, scale, MovementMath.FallDrag(vy, Movement.Fall))
		for _ = 1, per do
			vy += (lift - G) * h
		end
		t += per * h
	end
	return vy
end

test("terminal fall speed holds at 10..60 FPS", function()
	for _, fps in { 60, 30, 15, 10 } do
		near(-fallTo(fps, 4, 0), Movement.Fall.TerminalSpeed, 1.5, `{fps} FPS`)
	end
end)

test("release float falls slower and matches across frame rates", function()
	local a, b =
		fallTo(60, 0.5, Movement.Grapple.ReleaseFloatTime), fallTo(10, 0.5, Movement.Grapple.ReleaseFloatTime)
	check(-a < G * 0.5 * 0.75, `slower than free fall ({a})`)
	near(a, b, 2.5, "10 vs 60 FPS")
end)

------------------------------------------------------------------------------------------------------
-- Offline sim of the controller's ground / slide / air path (mirrors MovementController.step).
-- Toy world: flat floor at y = 0, optional wall at x = wallX, R15-like root (half height 1, HipHeight 2).
-- Physics at 240 Hz: the mover pulls horizontal velocity toward its target at Mover.MaxAccel, gravity
-- and the vertical assist act on Y, the "Humanoid" holds the root at HipHeight above the floor.

type Sim = {
	t: number,
	x: number,
	y: number,
	z: number,
	vx: number,
	vy: number,
	vz: number,
	hip: number,
	defaultHip: number,
	-- controller
	vel: { number },
	target: { number },
	prevActual: { number },
	moverActive: boolean,
	filter: MovementMath.GroundFilter,
	grounded: boolean,
	wasGrounded: boolean,
	sliding: boolean,
	low: boolean,
	slideSpeed: number,
	slideDir: { number },
	slideStartedAt: number,
	hipDropUntil: number,
	modelTime: number,
	floatEndsAt: number,
	lift: number,
	state: string,
	-- metrics
	slideTime: number,
	airFramesWhileSliding: number,
	peakSpeed: number,
	maxDrop: number, -- largest per-frame horizontal speed loss
	apexFeet: number,
	lastSpeed: number,
	wallX: number?,
	onWall: boolean,
	wallSpeed: number,
	pulling: boolean,
	anchor: { number }?,
	minChainSpeed: number,
	chainActive: boolean,
	steps: { [string]: boolean },
	landings: number,
	landedSpeed: number?,
	leftGroundSpeed: number?,
}

local ROOT_HALF = 1

local function newSim(): Sim
	return {
		t = 0,
		x = 0,
		y = ROOT_HALF + 2,
		z = 0,
		vx = 0,
		vy = 0,
		vz = 0,
		hip = 2,
		defaultHip = 2,
		vel = { 0, 0 },
		target = { 0, 0 },
		prevActual = { 0, 0 },
		moverActive = false,
		filter = MovementMath.NewGroundFilter(),
		grounded = true,
		wasGrounded = true,
		sliding = false,
		low = false,
		slideSpeed = 0,
		slideDir = { 1, 0 },
		slideStartedAt = 0,
		hipDropUntil = 0,
		modelTime = -math.huge,
		floatEndsAt = 0,
		lift = 0,
		state = "Ground",
		slideTime = 0,
		airFramesWhileSliding = 0,
		peakSpeed = 0,
		maxDrop = 0,
		apexFeet = 0,
		lastSpeed = 0,
		wallX = nil,
		onWall = false,
		wallSpeed = 0,
		pulling = false,
		anchor = nil,
		minChainSpeed = math.huge,
		chainActive = false,
		steps = {},
		landings = 0,
		landedSpeed = nil,
		leftGroundSpeed = nil,
	}
end

local function feet(s: Sim): number
	return s.y - ROOT_HALF - s.hip
end

local function physics(s: Sim, seconds: number)
	local h = 1 / 240
	local n = math.floor(seconds / h + 0.5)
	for _ = 1, n do
		local a = s.anchor
		if s.pulling and a then
			local dx, dy, dz = a[1] - s.x, a[2] - s.y, a[3] - s.z
			local d = math.sqrt(dx * dx + dy * dy + dz * dz)
			local sp =
				math.min(Movement.Grapple.PullSpeed, math.sqrt(2 * Movement.Grapple.PullAccel * 0.8 * d))
			local tx, ty, tz = dx / d * sp, dy / d * sp, dz / d * sp
			local ex, ey, ez = tx - s.vx, ty - s.vy, tz - s.vz
			local e = math.sqrt(ex * ex + ey * ey + ez * ez)
			local k = math.min(1, Movement.Grapple.PullAccel * h / math.max(e, 1e-9))
			s.vx, s.vy, s.vz = s.vx + ex * k, s.vy + ey * k, s.vz + ez * k
			s.vy += G * h -- the pull's force limit includes gravity
		end
		if s.moverActive then
			s.vx, s.vz =
				MovementMath.MoveToward(s.vx, s.vz, s.target[1], s.target[2], Movement.Mover.MaxAccel * h)
		end
		s.vy += (s.lift - G) * h
		s.x += s.vx * h
		s.y += s.vy * h
		s.z += s.vz * h
		local wx = s.wallX
		if wx and s.x > wx then
			s.x = wx
			s.vx = math.min(s.vx, 0)
		end
		-- Humanoid floor support: hold the feet on the floor (y = 0) once they reach it.
		if feet(s) <= 0 and s.vy <= 0 and not s.pulling then
			s.y = ROOT_HALF + s.hip
			s.vy = 0
		end
		s.apexFeet = math.max(s.apexFeet, feet(s))
	end
end

local function setHorizontalNow(s: Sim, x: number, z: number)
	s.vel = { x, z }
	s.target = { x, z }
	s.prevActual = { x, z }
	s.modelTime = s.t
	s.vx, s.vz = x, z
end

local function setLow(s: Sim, on: boolean)
	if on == s.low then
		return
	end
	s.low = on
	if on then
		s.hipDropUntil = s.t + Movement.Ground.HipDropWindow
		s.hip = Movement.Slide.LowHipHeight
		s.vy = math.min(s.vy, -Movement.Slide.StanceDropSpeed)
	else
		s.hipDropUntil = 0
		s.hip = s.defaultHip
		if feet(s) < 0 then
			s.y = ROOT_HALF + s.hip
		end
	end
end

local function startSlide(s: Sim): boolean
	local entry = math.max(hypot(s.vx, s.vz), hypot(s.vel[1], s.vel[2]))
	local speed = MovementMath.SlideEntrySpeed(entry, Movement.Slide, MAXC)
	if not speed then
		return false
	end
	local m = hypot(s.vel[1], s.vel[2])
	local dx, dz = if m > 1e-3 then s.vel[1] / m else 1, if m > 1e-3 then s.vel[2] / m else 0
	s.sliding = true
	s.slideStartedAt = s.t
	s.slideDir = { dx, dz }
	s.slideSpeed = speed
	setLow(s, true)
	setHorizontalNow(s, dx * speed, dz * speed)
	s.state = "Slide"
	return true
end

local function endSlide(s: Sim)
	if not s.sliding then
		return
	end
	s.sliding = false
	-- catch the slide up to now, as MovementController.endSlide
	local elapsed = math.clamp(s.t - s.modelTime, 0, Movement.MaxStepDt)
	s.slideSpeed =
		MovementMath.StepSlide(s.slideSpeed, s.slideDir[1], s.slideDir[2], 0, 0, 0, S, MAXC, elapsed)
	s.modelTime = s.t
	s.vel = { s.slideDir[1] * s.slideSpeed, s.slideDir[2] * s.slideSpeed }
	setLow(s, false) -- no ceiling in the toy world
end

local function jump(s: Sim, speed: number)
	if s.sliding then
		endSlide(s)
	end
	setLow(s, false)
	s.vy = speed
	MovementMath.ForceAir(s.filter, s.t, Movement.Ground.JumpHold)
	s.grounded = false
	s.wasGrounded = false
	s.leftGroundSpeed = hypot(s.vx, s.vz)
end

-- One controller frame (MovementController.step for the ground / slide / air path).
local function controllerStep(s: Sim, dt: number, input: { number }, sprint: boolean)
	if s.pulling then
		s.moverActive = false
		s.filter.grounded = false
		s.grounded, s.wasGrounded = false, false
		s.lift = 0
		return
	end
	local actual = { s.vx, s.vz }
	local bumped = false
	if s.moverActive then
		local x, z, b = MovementMath.Reconcile(
			s.vel[1],
			s.vel[2],
			actual[1],
			actual[2],
			s.prevActual[1],
			s.prevActual[2],
			s.target[1],
			s.target[2],
			Movement.Mover.MaxAccel,
			dt,
			Movement.Mover.ReconcileTolerance
		)
		s.vel = { x, z }
		bumped = b
	else
		s.vel = actual
	end

	local drop = if s.t < s.hipDropUntil then s.defaultHip - s.hip else 0
	local tol = MovementMath.GroundTolerance(Movement.Ground.SnapTolerance, drop)
	local raw =
		MovementMath.IsGroundContact(feet(s), 1, tol, Movement.Ground.MaxSlopeDeg, s.vy, Movement.Ground)
	s.grounded = MovementMath.UpdateGroundFilter(s.filter, raw, s.vy, s.t, Movement.Ground)
	if s.grounded and not s.wasGrounded then
		s.landedSpeed = hypot(s.vel[1], s.vel[2])
		s.landings += 1
		s.onWall = false
		s.floatEndsAt = 0
	end
	s.wasGrounded = s.grounded

	-- as MovementController.takeModelDt: advance the model only by the time since it was last advanced
	local function take(): number
		local d = math.clamp(s.t - s.modelTime, 0, dt)
		s.modelTime = s.t
		return d
	end
	local tx, tz: number? = nil, nil
	if s.onWall then
		-- wall along +X on the -Z side (normal +Z); speed bleeds at AirDecel
		local d = take()
		s.wallSpeed = math.max(s.wallSpeed - Movement.Momentum.AirDecel * d, 0)
		s.vel = { s.wallSpeed, 0 }
		local ahead = math.max(s.wallSpeed - Movement.Momentum.AirDecel * dt * 0.5, 0)
		tx, tz = ahead, 0
		s.state = "WallRun"
	end
	if not tx and s.sliding then
		if not s.grounded then
			endSlide(s)
		elseif s.t - s.slideStartedAt >= Movement.Slide.Duration - 1e-9 then
			endSlide(s)
		else
			local mdt = take()
			if bumped then
				s.slideSpeed =
					math.min(s.slideSpeed, math.max(hypot(s.vel[1], s.vel[2]), Movement.Slide.CrouchSpeed))
			end
			local sp, dx, dz = MovementMath.StepSlide(
				s.slideSpeed,
				s.slideDir[1],
				s.slideDir[2],
				input[1],
				input[2],
				0,
				S,
				MAXC,
				mdt
			)
			s.slideSpeed, s.slideDir = sp, { dx, dz }
			s.vel = { dx * sp, dz * sp }
			local ts, ddx, ddz = MovementMath.StepSlide(sp, dx, dz, input[1], input[2], 0, S, MAXC, dt * 0.5)
			tx, tz = ddx * ts, ddz * ts
			s.state = "Slide"
		end
	end
	if not tx then
		local p = if s.grounded
			then MovementMath.GroundParams(Movement, sprint, false)
			else MovementMath.AirParams(Movement, sprint)
		local x, z = MovementMath.StepPlanar(s.vel[1], s.vel[2], input[1], input[2], p, take())
		s.vel = { x, z }
		tx, tz = MovementMath.StepPlanar(x, z, input[1], input[2], p, dt * 0.5)
		s.state = if s.grounded then (if sprint then "Sprint" else "Ground") else "Air"
	end
	s.target = { tx :: number, tz :: number }
	s.prevActual = actual
	s.moverActive = true

	-- vertical assist
	if s.grounded then
		s.lift = 0
	else
		local scale = MovementMath.GravityScale(
			s.onWall,
			s.floatEndsAt - s.t,
			s.vy,
			Movement.Wallrun.GravityScale,
			Movement.Grapple
		)
		s.lift = MovementMath.LiftAccel(G, scale, MovementMath.FallDrag(s.vy, Movement.Fall))
	end
end

type Event = { at: number, kind: string }

-- Runs a scripted input sequence. `inputAt(t)` returns WASD and sprint.
local function runSim(
	fps: number,
	total: number,
	events: { Event },
	inputAt: (number) -> ({ number }, boolean),
	setup: ((Sim) -> ())?
): Sim
	local s = newSim()
	if setup then
		setup(s)
	end
	local dt = 1 / fps
	local nextEvent = 1
	local frames = math.floor(total * fps + 0.5)
	for frame = 1, frames do
		s.t = (frame - 1) / fps -- integer frame clock (no float drift in event timing)
		-- input events arrive before the render step
		while events[nextEvent] and events[nextEvent].at <= s.t + 1e-9 do
			local e = events[nextEvent]
			nextEvent += 1
			local wasSliding, wasOnWall, wasPulling, wasGrounded = s.sliding, s.onWall, s.pulling, s.grounded
			if e.kind == "slide" and s.grounded and not s.sliding then
				startSlide(s)
			elseif e.kind == "jump" and s.grounded then
				jump(s, Movement.LaunchSpeed(Movement.JumpHeight, G))
			elseif e.kind == "wallrun" and not s.grounded then
				local w = Movement.Wallrun
				s.onWall = true
				s.chainActive = true
				s.landings = 0
				s.wallSpeed = math.max(hypot(s.vel[1], s.vel[2]), w.MinSpeed)
				setHorizontalNow(s, s.wallSpeed, 0)
				s.vy = math.clamp(s.vy, w.EntryMinRise, w.EntryMaxRise)
			elseif e.kind == "walljump" and s.onWall then
				s.onWall = false
				setHorizontalNow(s, s.wallSpeed, Movement.Wallrun.WallJumpAwaySpeed)
				s.vy = Movement.LaunchSpeed(Movement.Wallrun.WallJumpHeight, G)
				MovementMath.ForceAir(s.filter, s.t, Movement.Ground.JumpHold)
			elseif e.kind == "attach" then
				s.pulling = true
				s.anchor = { s.x + 60, s.y + 20, s.z }
				s.floatEndsAt = 0
			elseif e.kind == "release" and s.pulling then
				s.pulling = false
				s.vel = { s.vx, s.vz }
				s.moverActive = false
				s.modelTime = s.t -- MovementController.endPull
				s.floatEndsAt = s.t + Movement.Grapple.ReleaseFloatTime
			end
			-- record which scripted steps really happened
			local happened = (e.kind == "slide" and s.sliding and not wasSliding)
				or (e.kind == "jump" and wasGrounded and not s.grounded)
				or (e.kind == "wallrun" and s.onWall and not wasOnWall)
				or (e.kind == "walljump" and wasOnWall and not s.onWall)
				or (e.kind == "attach" and s.pulling and not wasPulling)
				or (e.kind == "release" and wasPulling and not s.pulling)
			if happened then
				s.steps[e.kind] = true
			end
		end
		local input, sprint = inputAt(s.t)
		local before = s.sliding
		controllerStep(s, dt, input, sprint)
		if s.sliding or before then
			if s.sliding then
				s.slideTime += dt
			end
			if not s.grounded and s.sliding then
				s.airFramesWhileSliding += 1
			end
		end
		physics(s, dt)
		local sp = hypot(s.vx, s.vz)
		if s.chainActive and s.landings == 0 then
			s.minChainSpeed = math.min(s.minChainSpeed, sp)
		end
		s.peakSpeed = math.max(s.peakSpeed, sp)
		s.maxDrop = math.max(s.maxDrop, s.lastSpeed - sp)
		s.lastSpeed = sp
	end
	return s
end

local FPS_LIST = { 60, 30, 15, 10 }
local function forward(_t: number): ({ number }, boolean)
	return { 1, 0 }, true
end
-- Starts at a steady run so the first key press (seen up to one frame late at low FPS) is not compared.
local function running(speed: number): (Sim) -> ()
	return function(s: Sim)
		s.vx = speed
		s.vel = { speed, 0 }
		s.target = { speed, 0 }
		s.prevActual = { speed, 0 }
		s.moverActive = true
	end
end

print("Sim: sprint + W, then C (flat ground)")
local slideRuns: { [number]: Sim } = {}
for _, fps in FPS_LIST do
	slideRuns[fps] =
		runSim(fps, 2.4, { { at = 1.0, kind = "slide" } }, forward, running(Movement.SprintSpeed))
	local s = slideRuns[fps]
	print(
		string.format(
			"    %2d FPS: x %.2f  peak %.1f  slide %.2fs  air frames while sliding %d  end speed %.1f",
			fps,
			s.x,
			s.peakSpeed,
			s.slideTime,
			s.airFramesWhileSliding,
			hypot(s.vx, s.vz)
		)
	)
end

test("slide gives a visible boost, stays grounded and lasts its duration at every FPS", function()
	for _, fps in FPS_LIST do
		local s = slideRuns[fps]
		-- sampled at frame ends, so the first sample already lost up to 1.5 frames of slide friction
		local floor = Movement.SprintSpeed + S.InitialBoost - S.Friction * 1.5 / fps - 0.5
		check(s.peakSpeed >= floor, `{fps} FPS boost (peak {s.peakSpeed})`)
		check(s.airFramesWhileSliding == 0, `{fps} FPS never airborne while sliding`)
		near(s.slideTime, S.Duration, 1 / fps + 1e-6, `{fps} FPS slide duration`)
	end
end)

test("slide distance matches across 60/30/15/10 FPS", function()
	for _, fps in FPS_LIST do
		near(slideRuns[fps].x, slideRuns[60].x, 0.25, `{fps} vs 60 FPS position`)
	end
end)

test("no abrupt speed loss after the slide (only friction / decel rates)", function()
	for _, fps in FPS_LIST do
		local s = slideRuns[fps]
		local allowed = math.max(S.Friction, Movement.Momentum.GroundDecel) / fps + 0.5
		check(s.maxDrop <= allowed, `{fps} FPS max per-frame drop {s.maxDrop} > {allowed}`)
	end
end)

local function slideTimeWith(window: number, grace: number): number
	local g = Movement.Ground
	local savedWindow, savedGrace = g.HipDropWindow, g.UngroundedGrace
	g.HipDropWindow, g.UngroundedGrace = window, grace
	local ok, result = pcall(function()
		return runSim(60, 2.4, { { at = 1.0, kind = "slide" } }, forward, running(Movement.SprintSpeed)).slideTime
	end)
	g.HipDropWindow, g.UngroundedGrace = savedWindow, savedGrace
	if not ok then
		error(result, 0)
	end
	return result
end

test("regression: with neither safeguard the sim reproduces 'slide triggers but stands up'", function()
	local t = slideTimeWith(0, 0)
	check(t < 0.2, `slide should end at once without both safeguards (lasted {t})`)
end)

test("either safeguard alone (HipHeight-drop tolerance or ungrounded grace) keeps the slide", function()
	near(slideTimeWith(Movement.Ground.HipDropWindow, 0), S.Duration, 1 / 60 + 1e-6, "drop tolerance only")
	near(slideTimeWith(0, Movement.Ground.UngroundedGrace), S.Duration, 1 / 60 + 1e-6, "grace only")
end)

print("Sim: walk + W (no shift), then C")
test("a walk-speed run also slides, with the smaller boost", function()
	for _, fps in FPS_LIST do
		local s = runSim(fps, 2.0, { { at = 1.0, kind = "slide" } }, function()
			return { 1, 0 }, false
		end, running(Movement.WalkSpeed))
		local floor = Movement.WalkSpeed + S.RunBoost - S.Friction * 1.5 / fps - 0.5
		check(s.peakSpeed >= floor, `{fps} FPS peak {s.peakSpeed}`)
		near(s.slideTime, S.Duration, 1 / fps + 1e-6, `{fps} FPS duration`)
	end
end)

print("Sim: sprint -> slide -> slide jump -> land")
local jumpRuns: { [number]: Sim } = {}
for _, fps in FPS_LIST do
	jumpRuns[fps] = runSim(
		fps,
		2.6,
		{ { at = 1.0, kind = "slide" }, { at = 1.4, kind = "jump" } },
		forward,
		running(Movement.SprintSpeed)
	)
	local s = jumpRuns[fps]
	print(
		string.format(
			"    %2d FPS: x %.2f  take-off %.1f  landed %.1f  apex %.2f",
			fps,
			s.x,
			s.leftGroundSpeed or -1,
			s.landedSpeed or -1,
			s.apexFeet
		)
	)
end

test("slide jump keeps the slide speed, reaches jump height and keeps speed on landing", function()
	for _, fps in FPS_LIST do
		local s = jumpRuns[fps]
		local tk = s.leftGroundSpeed or 0
		check(tk > Movement.SprintSpeed + 2, `{fps} FPS take-off speed {tk}`)
		near(s.apexFeet, Movement.JumpHeight, 0.2, `{fps} FPS apex`)
		local landed = s.landedSpeed or 0
		check(landed >= tk - Movement.Momentum.AirDecel * 0.7 - 1, `{fps} FPS landing speed {landed} vs {tk}`)
		near(s.x, jumpRuns[60].x, 0.25, `{fps} vs 60 FPS position`)
	end
end)

print("Sim: grapple release at 90 studs/s, high up (stays airborne), release float, no input")
local releaseRuns: { [number]: Sim } = {}
for _, fps in FPS_LIST do
	releaseRuns[fps] = runSim(fps, 1.2, {}, function()
		return { 0, 0 }, false
	end, function(s)
		s.y = 120
		s.vx, s.vy = 90, 10
		s.vel = { 90, 0 }
		s.grounded, s.wasGrounded = false, false
		s.filter.grounded = false
		s.floatEndsAt = Movement.Grapple.ReleaseFloatTime
		s.modelTime = 0 -- MovementController.endPull stamps the model clock at release
	end)
	local s = releaseRuns[fps]
	print(string.format("    %2d FPS: x %.2f  y %.2f  speed %.1f", fps, s.x, s.y, hypot(s.vx, s.vz)))
end

test("release arc keeps speed and matches across frame rates", function()
	for _, fps in FPS_LIST do
		local s = releaseRuns[fps]
		near(hypot(s.vx, s.vz), 90 - Movement.Momentum.AirDecel * 1.2, 0.6, `{fps} FPS speed after 1.2 s`)
		near(s.x, releaseRuns[60].x, 0.25, `{fps} vs 60 FPS x`)
		near(s.y, releaseRuns[60].y, 1.5, `{fps} vs 60 FPS y`)
	end
end)

print("Sim: slide into a wall")
test("a wall stops the slide without pushing through, then movement continues", function()
	for _, fps in FPS_LIST do
		local s = runSim(fps, 2.0, { { at = 1.0, kind = "slide" } }, forward, function(sim)
			sim.wallX = 38
		end)
		check(s.x <= 38 + 1e-6, `{fps} FPS stopped at the wall`)
		check(math.abs(s.vx) < 1, `{fps} FPS no stored speed against the wall ({s.vx})`)
	end
end)

print("Sim: sprint -> slide -> jump -> wallrun -> wall jump -> grapple -> release -> land")
local chainRuns: { [number]: Sim } = {}
for _, fps in FPS_LIST do
	chainRuns[fps] = runSim(fps, 5.0, {
		{ at = 0.4, kind = "slide" },
		{ at = 0.8, kind = "jump" },
		{ at = 1.0, kind = "wallrun" },
		{ at = 1.4, kind = "walljump" },
		{ at = 1.6, kind = "attach" },
		{ at = 2.4, kind = "release" },
	}, forward, running(Movement.SprintSpeed))
	local s = chainRuns[fps]
	print(
		string.format(
			"    %2d FPS: x %.2f  z %.2f  min speed in chain %.1f  peak %.1f  landed %.1f  state %s",
			fps,
			s.x,
			s.z,
			s.minChainSpeed,
			s.peakSpeed,
			s.landedSpeed or -1,
			s.state
		)
	)
end

test("the full chain never stalls and ends in the same place at 60/30/15/10 FPS", function()
	for _, fps in FPS_LIST do
		local s = chainRuns[fps]
		for _, kind in { "slide", "jump", "wallrun", "walljump", "attach", "release" } do
			check(s.steps[kind] == true, `{fps} FPS chain step {kind} did not happen`)
		end
		check(s.minChainSpeed >= Movement.Wallrun.MinSpeed, `{fps} FPS stalled (min speed {s.minChainSpeed})`)
		check(s.landings >= 1 and s.grounded, `{fps} FPS landed`)
		near(s.x, chainRuns[60].x, 1.0, `{fps} vs 60 FPS x`)
		near(s.z, chainRuns[60].z, 1.0, `{fps} vs 60 FPS z`)
	end
end)

print(`\n{passed} passed, {failed} failed`)
if failed > 0 then
	error("movement tests failed")
end
