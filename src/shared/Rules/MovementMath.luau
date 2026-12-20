--!strict
--[[
	MovementMath (owner: karton-movement). Pure, no Roblox APIs; unit-tested by tests/movement.spec.luau.

	The math behind MovementController's one horizontal mover, slide, ground check and vertical assist.
	Horizontal vectors are passed as two numbers (x, z) so the module runs in Lune without Vector3.
	Every rate is per second and every integrator substeps at SUBSTEP, so a step of dt gives the same
	result at 10 or 60 FPS (to within one substep).

	Callers pass their config tables in (Shared.Config.Movement sections); nothing here is tuning.
]]

local MovementMath = {}

-- Integration substep (s). Matches Roblox's 240 Hz physics step.
MovementMath.SUBSTEP = 1 / 240

local EPS = 1e-4

------------------------------------------------------------------------------------------------------
-- Planar helpers

local function hypot(x: number, z: number): number
	return math.sqrt(x * x + z * z)
end
MovementMath.Hypot = hypot

-- Moves (vx, vz) toward (tx, tz) by at most maxDelta.
function MovementMath.MoveToward(
	vx: number,
	vz: number,
	tx: number,
	tz: number,
	maxDelta: number
): (number, number)
	local dx, dz = tx - vx, tz - vz
	local d = hypot(dx, dz)
	if d <= maxDelta or d < EPS then
		return tx, tz
	end
	local k = maxDelta / d
	return vx + dx * k, vz + dz * k
end

-- Rotates unit (dx, dz) toward unit (ux, uz) by at most maxAngle radians.
function MovementMath.TurnToward(
	dx: number,
	dz: number,
	ux: number,
	uz: number,
	maxAngle: number
): (number, number)
	local dot = math.clamp(dx * ux + dz * uz, -1, 1)
	local angle = math.acos(dot)
	if angle <= maxAngle then
		return ux, uz
	end
	-- Sign of the turn: cross product (y component of d x u in a right-handed X/Z plane).
	local cross = dz * ux - dx * uz
	local a = if cross >= 0 then maxAngle else -maxAngle
	local c, s = math.cos(a), math.sin(a)
	-- Rotation about +Y: x' = x cos + z sin, z' = -x sin + z cos
	local rx, rz = dx * c + dz * s, -dx * s + dz * c
	local m = hypot(rx, rz)
	if m < EPS then
		return ux, uz
	end
	return rx / m, rz / m
end

------------------------------------------------------------------------------------------------------
-- Horizontal acceleration model (ground, air, crouch)

export type PlanarParams = {
	MaxSpeed: number, -- speed WASD asks for at full input (walk / sprint / crouch)
	Accel: number, -- toward the WASD velocity while at or below MaxSpeed
	Friction: number, -- toward rest without input while at or below MaxSpeed (0 = keep drifting)
	OverDecel: number, -- carried speed above MaxSpeed bleeds off at this rate
	BrakeDecel: number, -- WASD opposite to the motion while carrying speed
	TurnRate: number, -- radians/s a carried heading turns toward WASD (keeps the speed)
	MaxCarried: number, -- hard cap on horizontal speed
}

-- One substep. (wx, wz) is the WASD direction with magnitude 0..1.
local function planarSubstep(
	vx: number,
	vz: number,
	wx: number,
	wz: number,
	p: PlanarParams,
	h: number
): (number, number)
	local s = hypot(vx, vz)
	local w = hypot(wx, wz)
	if w > 0.05 then
		local ux, uz = wx / w, wz / w
		local cap = p.MaxSpeed * math.min(w, 1)
		if s > cap + EPS and s > EPS then
			-- Carrying momentum: keep it, turn the heading, bleed the excess smoothly.
			local dx, dz = vx / s, vz / s
			if dx * ux + dz * uz < -0.5 then
				s = math.max(cap, s - p.BrakeDecel * h)
				if s <= cap + EPS then
					-- Braked down to the input speed: from here the normal accel reverses the motion.
					return dx * s, dz * s
				end
			else
				dx, dz = MovementMath.TurnToward(dx, dz, ux, uz, p.TurnRate * h)
				s = math.max(cap, s - p.OverDecel * h)
			end
			s = math.min(s, p.MaxCarried)
			return dx * s, dz * s
		end
		return MovementMath.MoveToward(vx, vz, ux * cap, uz * cap, p.Accel * h)
	end
	-- No input: carried speed above MaxSpeed bleeds at OverDecel, the rest at Friction.
	if s < EPS then
		return 0, 0
	end
	local rate = if s > p.MaxSpeed + EPS then p.OverDecel else p.Friction
	local ns = math.max(s - rate * h, 0)
	if s > p.MaxSpeed + EPS then
		ns = math.max(ns, p.MaxSpeed) -- next substep continues with Friction
	end
	ns = math.min(ns, p.MaxCarried)
	return vx / s * ns, vz / s * ns
end

-- Advances the horizontal velocity by dt with fixed substeps (frame-rate independent).
function MovementMath.StepPlanar(
	vx: number,
	vz: number,
	wx: number,
	wz: number,
	p: PlanarParams,
	dt: number
): (number, number)
	if dt <= 0 then
		return vx, vz
	end
	local n = math.max(1, math.ceil(dt / MovementMath.SUBSTEP - 1e-6))
	local h = dt / n
	for _ = 1, n do
		vx, vz = planarSubstep(vx, vz, wx, wz, p, h)
	end
	return vx, vz
end

-- Ground parameters. `cfg` is Config/Movement.
function MovementMath.GroundParams(cfg: any, sprinting: boolean, crouching: boolean): PlanarParams
	local m = cfg.Momentum
	local maxSpeed = if crouching
		then cfg.Slide.CrouchSpeed
		elseif sprinting then cfg.SprintSpeed
		else cfg.WalkSpeed
	return {
		MaxSpeed = maxSpeed,
		Accel = m.GroundAccel,
		Friction = m.GroundFriction,
		OverDecel = m.GroundDecel,
		BrakeDecel = m.GroundBrakeDecel,
		TurnRate = m.GroundTurnRate,
		MaxCarried = m.MaxCarriedSpeed,
	}
end

-- Air parameters (low control, momentum kept).
function MovementMath.AirParams(cfg: any, sprinting: boolean): PlanarParams
	local m = cfg.Momentum
	return {
		MaxSpeed = if sprinting then cfg.SprintSpeed else cfg.WalkSpeed,
		Accel = m.AirAccel,
		Friction = m.AirFriction,
		OverDecel = m.AirDecel,
		BrakeDecel = m.AirBrakeDecel,
		TurnRate = m.AirTurnRate,
		MaxCarried = m.MaxCarriedSpeed,
	}
end

------------------------------------------------------------------------------------------------------
-- Mover reconciliation

--[[
	The mover drives the root toward a target velocity with a force limited to maxAccel. Between frames
	the actual velocity should have moved from prevActual toward prevTarget by maxAccel * dt. If it is
	further from the target than that (plus tol), something blocked it (a wall, a player, a ledge lip):
	the model adopts the actual velocity, so speed is lost only to real collisions, never to frame timing.
	Returns the velocity to integrate from and whether a bump was detected.
]]
function MovementMath.Reconcile(
	ix: number,
	iz: number,
	ax: number,
	az: number,
	pax: number,
	paz: number,
	ptx: number,
	ptz: number,
	maxAccel: number,
	dt: number,
	tol: number
): (number, number, boolean)
	local ex, ez = MovementMath.MoveToward(pax, paz, ptx, ptz, maxAccel * dt)
	local expectedErr = hypot(ptx - ex, ptz - ez)
	local err = hypot(ptx - ax, ptz - az)
	if err > expectedErr + tol then
		return ax, az, true
	end
	return ix, iz, false
end

------------------------------------------------------------------------------------------------------
-- Slide

-- Slide speed on entry, or nil if too slow to slide. Full boost from a sprint, a smaller one from a run.
function MovementMath.SlideEntrySpeed(entry: number, slideCfg: any, maxCarried: number): number?
	if entry < slideCfg.MinSpeedToSlide then
		return nil
	end
	local boost = if entry >= slideCfg.FullBoostSpeed then slideCfg.InitialBoost else slideCfg.RunBoost
	return math.min(entry + boost, maxCarried)
end

-- Horizontal acceleration gravity gives a slide on a slope (positive = downhill along the slide).
-- (nx, ny, nz) is the floor normal (unit), (dx, dz) the slide direction (unit).
function MovementMath.SlopeAccel(
	nx: number,
	ny: number,
	nz: number,
	dx: number,
	dz: number,
	gravity: number
): number
	-- Along-slope gravity is g sin(theta); its horizontal part is g sin(theta) cos(theta) = g * |n_h| * n_y,
	-- pointing along the horizontal part of the normal (downhill).
	if ny <= 0 or ny >= 1 then
		return 0
	end
	return gravity * ny * (nx * dx + nz * dz)
end

-- Advances slide speed and direction. (wx, wz) is WASD (magnitude 0..1); steering only turns.
function MovementMath.StepSlide(
	speed: number,
	dx: number,
	dz: number,
	wx: number,
	wz: number,
	slopeAccel: number,
	slideCfg: any,
	maxCarried: number,
	dt: number
): (number, number, number)
	if dt <= 0 then
		return speed, dx, dz
	end
	local w = hypot(wx, wz)
	if w > 0.1 then
		dx, dz = MovementMath.TurnToward(dx, dz, wx / w, wz / w, slideCfg.SteerRate * dt)
	end
	local s = speed + (slopeAccel * slideCfg.SlopeGravityScale - slideCfg.Friction) * dt
	s = math.clamp(s, math.min(slideCfg.CrouchSpeed, speed), maxCarried)
	return s, dx, dz
end

------------------------------------------------------------------------------------------------------
-- Ground check

-- Height of the feet above the contact point (negative = feet below it, for example while standing up).
function MovementMath.FeetGap(
	rootY: number,
	rootHalfHeight: number,
	hipHeight: number,
	contactY: number
): number
	return (rootY - rootHalfHeight - hipHeight) - contactY
end

-- Distance below the feet that still counts as standing. Grows by `hipDrop` right after the HipHeight
-- was lowered (the root is still falling into the low stance).
function MovementMath.GroundTolerance(snap: number, hipDrop: number): number
	return snap + math.max(hipDrop, 0)
end

-- One raw contact sample. Rising fast with the feet clearly off the floor is never a contact (a jump).
function MovementMath.IsGroundContact(
	gap: number,
	normalY: number,
	tolerance: number,
	maxSlopeDeg: number,
	vy: number,
	groundCfg: any
): boolean
	if gap > tolerance then
		return false
	end
	if normalY < math.cos(math.rad(maxSlopeDeg)) then
		return false
	end
	if vy > groundCfg.LeaveRiseSpeed and gap > groundCfg.RisingGap then
		return false
	end
	return true
end

export type GroundFilter = {
	grounded: boolean,
	lostAt: number?, -- when raw contact was last lost while still counted as grounded
	airUntil: number, -- forced airborne (jump) until this time while rising
	leftAt: number, -- when the ground was really left (contact lost, not when the grace ran out)
}

function MovementMath.NewGroundFilter(): GroundFilter
	return { grounded = true, lostAt = nil, airUntil = -math.huge, leftAt = -math.huge }
end

-- Filters raw contacts: landing is immediate, leaving the ground waits `grace` seconds unless rising
-- faster than LeaveRiseSpeed (a jump or a ramp launch) or a jump forced it.
function MovementMath.UpdateGroundFilter(
	f: GroundFilter,
	raw: boolean,
	vy: number,
	now: number,
	groundCfg: any
): boolean
	if now < f.airUntil and vy > 0 then
		f.grounded = false
		f.lostAt = nil
		return false
	end
	if raw then
		f.grounded = true
		f.lostAt = nil
		return true
	end
	if not f.grounded then
		return false
	end
	if vy > groundCfg.LeaveRiseSpeed then
		f.grounded = false
		f.leftAt = f.lostAt or now
		f.lostAt = nil
		return false
	end
	local lost = f.lostAt or now
	f.lostAt = lost
	if now - lost >= groundCfg.UngroundedGrace then
		f.grounded = false
		f.leftAt = lost
		f.lostAt = nil
		return false
	end
	return true
end

-- A jump (or any launch) leaves the ground now and ignores floor contacts for `hold` s while rising.
function MovementMath.ForceAir(f: GroundFilter, now: number, hold: number)
	f.grounded = false
	f.lostAt = nil
	f.airUntil = now + hold
	f.leftAt = now
end

------------------------------------------------------------------------------------------------------
-- Vertical assist (wallrun anti-gravity, release float, fall drag)

-- Fraction of gravity felt. floatLeft = seconds of release float left (<= 0 = none).
function MovementMath.GravityScale(
	onWall: boolean,
	floatLeft: number,
	vy: number,
	wallScale: number,
	grappleCfg: any
): number
	if onWall then
		return wallScale
	end
	if floatLeft > 0 and vy <= grappleCfg.ReleaseFloatMaxRise then
		local t = 1 - math.clamp(floatLeft / math.max(grappleCfg.ReleaseFloatTime, 1e-3), 0, 1)
		return grappleCfg.ReleaseFloatGravityScale + (1 - grappleCfg.ReleaseFloatGravityScale) * t * t
	end
	return 1
end

-- Smooth fall drag as a fraction of the felt gravity: 0 below DragStartSpeed, 1 at TerminalSpeed.
function MovementMath.FallDrag(vy: number, fallCfg: any): number
	local band = fallCfg.TerminalSpeed - fallCfg.DragStartSpeed
	if fallCfg.TerminalSpeed <= 0 or band <= 0 then
		return 0
	end
	return math.clamp((-vy - fallCfg.DragStartSpeed) / band, 0, fallCfg.MaxDragFactor)
end

-- Upward assist acceleration (studs/s^2; multiply by mass for the force).
function MovementMath.LiftAccel(gravity: number, scale: number, drag: number): number
	return gravity * ((1 - scale) + scale * drag)
end

return MovementMath
