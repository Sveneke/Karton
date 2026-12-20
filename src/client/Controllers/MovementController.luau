--!strict
--[[
	MovementController (owner: karton-movement)

	First-person PC traversal on the local, client-owned character: sprint, slide (with standing
	clearance), jump (jump buffer, coyote time), wallrun, wall jump and the shoulder grapple.
	Tuning: Shared.Config.Movement (TEMP). Math: Shared.Rules.MovementMath (pure, Lune-tested).

	Build 02 overhaul. One owner per axis, nothing fights:
	  - Ground: our own spherecast under the root (MovementMath ground filter: landing at once, leaving after
	    Ground.UngroundedGrace unless a jump or a fast rise). The HipHeight drop of a slide, a step or a bump
	    never counts as leaving the ground. Humanoid.FloorMaterial / state are not used.
	  - Horizontal (ground, sprint, slide, crouch, air, wallrun): ONE planar LinearVelocity ("mover") with a
	    force limit of mass * Mover.MaxAccel follows a velocity model integrated with fixed substeps
	    (MovementMath.StepPlanar / StepSlide). The mover target is the model half a frame ahead, so the
	    piecewise target matches the model at any frame rate. If the root is further behind the target than
	    the force limit explains, something blocked it and the model adopts the real velocity
	    (MovementMath.Reconcile): speed is lost to walls, never to frame timing.
	    The Humanoid gets a matching WalkSpeed + Move each frame only so it agrees (no braking against the
	    mover) and the default Animate script plays run animations. Gameplay speed never comes from it.
	  - Vertical: physics gravity plus one upward VectorForce ("vertical assist") for the wallrun
	    anti-gravity, the post-release float and the smooth fall drag (terminal speed). Jumps set Y velocity.
	  - Grapple pull: the mover and assist are off; Humanoid goes to Physics and one acceleration-limited
	    LinearVelocity pulls the root; an AlignOrientation keeps it upright facing the camera yaw.
	Rates are per second times dt (dt capped at Movement.MaxStepDt) or physics constraints. Timers use
	os.clock(). Input windows (jump / slide buffer) add the frame's dt because a landing is only seen on
	the next frame.

	Gravity: MovementService (server) owns Workspace.Gravity. Jump and wall-jump speeds are derived from it
	and the configured heights, and re-derived when it changes.

	Input: InputController actions only (Sprint, Slide, Jump, Grapple), bound once in Start. WASD comes from
	the PlayerModule ControlModule, or the WASD/arrow keys read directly when the controls are unavailable.
	Per-character state, constraints and connections are removed on CharacterAdded / Died / removal.

	Network: GrappleState("Attach", anchor, point) on attach, GrappleState("Release") exactly once when an
	attached pull ends for any reason. MovementState(state) on change, at most 1 per StateSendInterval.

	While crouched under something low after a slide, State stays "Slide" (Types.MoveState has no Crouch).
	GetSpeed() returns horizontal speed in studs/s. Build 02 API: Landed, GetVerticalSpeed, GetDebugInfo.
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Movement = require(Shared.Config.Movement)
local Controls = require(Shared.Config.Controls)
local MovementMath = require(Shared.Rules.MovementMath)
local Net = require(Shared.Net)
local Signal = require(Shared.Util.Signal)
local Types = require(Shared.Types)
local TagsModule = require(Shared.Tags)

local Tags = TagsModule.Tags
local Attributes = TagsModule.Attributes

type MoveState = Types.MoveState
type GrapplePhase = Types.GrapplePhase
type GrappleEndReason = Types.GrappleEndReason

export type DebugInfo = {
	State: MoveState,
	Speed: number,
	VerticalSpeed: number,
	GrapplePhase: GrapplePhase,
	SinceRelease: number?, -- seconds since the last attached pull ended (nil if never)
	CooldownLeft: number, -- seconds until the grapple can fire again (0 = ready)
	LastEndReason: GrappleEndReason?,
	FloatLeft: number, -- seconds left of the post-release reduced gravity (0 = none)
	Gravity: number, -- Workspace.Gravity
	-- Input diagnostics (Build 02 repair: sprint not working)
	SprintHeld: boolean, -- InputController's Sprint action is down
	ShiftDown: boolean, -- UserInputService sees LeftShift down (raw key)
	MoveInput: number, -- WASD magnitude from the PlayerModule controls (0..1)
	HasControls: boolean, -- PlayerModule controls were found
	WalkSpeed: number, -- current Humanoid.WalkSpeed
	HasCharacter: boolean, -- movement is set up on the current character
	StepError: string?, -- last error thrown by the movement step (nil = none)
	-- Build 02 overhaul
	Grounded: boolean, -- own ground check (filtered)
	RawGrounded: boolean, -- this frame's floor contact before the ungrounded grace
	GroundGap: number?, -- feet height above the floor contact (nil = no floor in reach)
	TargetSpeed: number, -- the horizontal mover's target speed (0 while off)
	MoverActive: boolean, -- the horizontal mover is driving the root
	Bumped: boolean, -- the last frame adopted the real velocity after a collision
}

-- Registered by MovementService on the server: parts in this group do not collide with Default.
-- Used for the upper body while low so the root alone defines the slide height.
local LOW_COLLISION_GROUP = "KartonLowStance"
local RENDER_STEP_NAME = "KartonMovement"
local PARAMS_REFRESH = 0.5

local MovementController = {
	Priority = 10,
	State = "Ground" :: MoveState,
	StateChanged = Signal.new() :: Signal.Signal<MoveState, MoveState>,
	Grapple = {
		Phase = "Idle" :: GrapplePhase,
		Point = nil :: Vector3?,
		Anchor = nil :: BasePart?,
		CooldownEndsAt = 0, -- os.clock()
		ReleasedAt = nil :: number?, -- os.clock() of the last attached pull ending
	},
	GrappleChanged = Signal.new() :: Signal.Signal<GrapplePhase>,
	-- Fires once per landing; arg = estimated downward speed at impact (studs/s, >= 0).
	Landed = Signal.new() :: Signal.Signal<number>,
}

type CharCtx = {
	character: Model,
	humanoid: Humanoid,
	root: BasePart,
	conns: { RBXScriptConnection },
	attachment: Attachment,
	mover: LinearVelocity, -- the one horizontal mover (planar)
	pull: LinearVelocity, -- grapple pull (only while attached)
	align: AlignOrientation,
	lift: VectorForce, -- the one vertical assist force (wallrun, release float, fall drag)
	defaultHipHeight: number,
	standClearance: number, -- free height above the feet needed to stand (measured, >= config minimum)
	lowParts: { [BasePart]: string },
}

local player = Players.LocalPlayer
local InputController: any = nil
local controls: any = nil -- PlayerModule ControlModule (WASD move vector)
local grappleNet: RemoteEvent? = nil
local stateNet: RemoteEvent? = nil

local ctx: CharCtx? = nil
local lastStepError: string? = nil -- shown in the Studio debug overlay

-- Held actions
local sprintHeld = false
local grappleHeld = false

-- Horizontal model (the one mover)
local vel = Vector3.zero -- model horizontal velocity (Y = 0)
local moverActive = false
local moverTarget = Vector3.zero -- what the mover drives toward (Y = 0)
local prevActual = Vector3.zero -- real horizontal velocity when the target was set
local frameActual = Vector3.zero -- real horizontal velocity this frame (or what we wrote into the root)
local bumped = false
local modelTime = -math.huge -- os.clock() up to which `vel` is integrated (steps and velocity writes)

-- Ground
local groundFilter = MovementMath.NewGroundFilter()
local grounded = true
local rawGrounded = true
local groundGap: number? = nil
local groundNormal = Vector3.yAxis
local hipDropUntil = 0 -- the tolerance includes the HipHeight drop until this time
local hipDrop = 0
local wasGrounded = true

-- Jump buffer / coyote time
local jumpPressedAt: number? = nil -- an airborne Jump press waiting for the landing
local airJumpAvailable = true -- false once any jump, wallrun or grapple used this airtime
local leftGroundAt = -math.huge

-- Airborne tracking (landing impact estimate)
local lastAirY = 0
local lastAirVy = 0

-- Release float
local floatEndsAt = 0
local lastEndReason: GrappleEndReason? = nil

-- Slide / low stance
local sliding = false
local crouching = false -- slide finished but something overhead keeps us low
local low = false
local jumpBlocked = false
local slideSpeed = 0
local slideDir = Vector3.zero
local slideStartedAt = 0
local lastSlideEndedAt = -math.huge
local slideQueuedAt: number? = nil

-- Wallrun
local wallPart: BasePart? = nil
local wallNormal = Vector3.zero
local wallStartedAt = 0
local wallrunsThisAir = 0
local lastWallPart: BasePart? = nil
local lastWallNormal = Vector3.zero
local lastWallLeftAt = -math.huge

-- Grapple internals
local deployStartedAt = 0
local attachedAt = 0
local retractStartedAt = 0
local lineBlockedSince: number? = nil
local attachReported = false -- an "Attach" went out and its "Release" has not

-- State replication
local pendingStateSend = false
local lastSentState: MoveState? = nil
local lastStateSentAt = -math.huge

-- Raycast filters
local excludeParams = RaycastParams.new()
excludeParams.FilterType = Enum.RaycastFilterType.Exclude
local solidParams = RaycastParams.new() -- same filter, respects CanCollide (ground, standing clearance)
solidParams.FilterType = Enum.RaycastFilterType.Exclude
solidParams.RespectCanCollide = true
local paramsRefreshedAt = -math.huge

-- Per-frame grapple target cache (HUD may call GetGrappleTarget every frame)
local frameId = 0
local targetFrameId = -1
local cachedAnchor: BasePart? = nil
local cachedPoint: Vector3? = nil

local lowGroupReady = false

------------------------------------------------------------------------------------------------------
-- Helpers

local function horizontal(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function unitOr(v: Vector3, fallback: Vector3): Vector3
	if v.Magnitude > 1e-3 then
		return v.Unit
	end
	return fallback
end

local function jumpSpeed(): number
	return Movement.LaunchSpeed(Movement.JumpHeight, Workspace.Gravity)
end

local function wallJumpSpeed(): number
	return Movement.LaunchSpeed(Movement.Wallrun.WallJumpHeight, Workspace.Gravity)
end

local function refreshParams(force: boolean)
	local now = os.clock()
	if not force and now - paramsRefreshedAt < PARAMS_REFRESH then
		return
	end
	paramsRefreshedAt = now
	local list: { Instance } = {}
	for _, other in Players:GetPlayers() do
		if other.Character then
			table.insert(list, other.Character)
		end
	end
	for _, inst in CollectionService:GetTagged(Tags.Cosmetic) do
		table.insert(list, inst)
	end
	for _, inst in CollectionService:GetTagged(Tags.PracticeTarget) do
		table.insert(list, inst)
	end
	excludeParams.FilterDescendantsInstances = list
	solidParams.FilterDescendantsInstances = list
end

-- WASD as the ControlModule's local move vector (X right, Z back). If the PlayerModule controls are
-- missing (Sven's Build 02 playtest: "controls no"), the same vector is built from the keys.
local function getMoveVector(): Vector3
	if controls then
		local ok, v = pcall(function()
			return controls:GetMoveVector()
		end)
		if ok and typeof(v) == "Vector3" then
			return v
		end
	end
	-- No ControlModule: read the movement keys directly. (Humanoid.MoveDirection is not safe here: this
	-- controller calls Humanoid:Move itself every frame, so reading it back could feed our own output
	-- in as input and keep the character running after the keys are released.)
	if UserInputService:GetFocusedTextBox() then
		return Vector3.zero
	end
	local function down(a: Enum.KeyCode, b: Enum.KeyCode): number
		return if UserInputService:IsKeyDown(a) or UserInputService:IsKeyDown(b) then 1 else 0
	end
	local x = down(Enum.KeyCode.D, Enum.KeyCode.Right) - down(Enum.KeyCode.A, Enum.KeyCode.Left)
	local z = down(Enum.KeyCode.S, Enum.KeyCode.Down) - down(Enum.KeyCode.W, Enum.KeyCode.Up)
	local v = Vector3.new(x, 0, z)
	if v.Magnitude > 1 then
		v = v.Unit
	end
	return v
end

-- WASD as a horizontal world direction relative to the camera yaw (magnitude 0..1).
local function worldInput(): Vector3
	local mv = getMoveVector()
	local camera = Workspace.CurrentCamera
	if mv.Magnitude < 0.05 or not camera then
		return Vector3.zero
	end
	local cf = camera.CFrame
	local flatLook = unitOr(horizontal(cf.LookVector), unitOr(horizontal(cf.UpVector), Vector3.new(0, 0, -1)))
	local right = flatLook:Cross(Vector3.yAxis)
	local dir = right * mv.X + flatLook * -mv.Z
	if dir.Magnitude > 1 then
		dir = dir.Unit
	end
	return dir
end

-- WASD relative to the full camera orientation (pitch included) for steering the pull.
local function cameraInput(): Vector3
	local mv = getMoveVector()
	local camera = Workspace.CurrentCamera
	if mv.Magnitude < 0.05 or not camera then
		return Vector3.zero
	end
	local cf = camera.CFrame
	local dir = cf.RightVector * mv.X + cf.LookVector * -mv.Z
	if dir.Magnitude > 1 then
		dir = dir.Unit
	end
	return dir
end

-- Sprint is held. Also reads the Sprint keys directly: if InputController ever misses the press (for
-- example a processed or dropped InputBegan), holding the key still sprints. A focused TextBox blocks it.
local function isSprinting(): boolean
	if sprintHeld then
		return true
	end
	if UserInputService:GetFocusedTextBox() then
		return false
	end
	for _, binding in Controls.Sprint do
		if typeof(binding) == "EnumItem" and binding.EnumType == Enum.KeyCode then
			if UserInputService:IsKeyDown(binding :: Enum.KeyCode) then
				return true
			end
		end
	end
	return false
end

local function setState(newState: MoveState)
	local old = MovementController.State
	if newState == old then
		return
	end
	MovementController.State = newState
	pendingStateSend = true
	MovementController.StateChanged:Fire(newState, old)
end

local function setPhase(phase: GrapplePhase)
	if MovementController.Grapple.Phase == phase then
		return
	end
	MovementController.Grapple.Phase = phase
	MovementController.GrappleChanged:Fire(phase)
end

local function applyJumpPower(c: CharCtx)
	c.humanoid.UseJumpPower = true
	c.humanoid.JumpPower = jumpSpeed()
end

-- Writes the horizontal velocity of the root at once (boosts, wall jumps) and keeps the mover and the
-- reconciliation in step with it, so the change is neither lagged nor mistaken for a bump.
local function setHorizontalNow(c: CharCtx, h: Vector3, vy: number?)
	vel = h
	moverTarget = h
	prevActual = h
	frameActual = h
	modelTime = os.clock()
	if moverActive then
		c.mover.PlaneVelocity = Vector2.new(h.X, h.Z)
	end
	local v = c.root.AssemblyLinearVelocity
	c.root.AssemblyLinearVelocity = Vector3.new(h.X, vy or v.Y, h.Z)
end

-- Seconds to advance the model now (since it was last advanced, at most one frame) and marks it advanced.
local function takeModelDt(frameDt: number): number
	local t = os.clock()
	local d = math.clamp(t - modelTime, 0, frameDt)
	modelTime = t
	return d
end

------------------------------------------------------------------------------------------------------
-- Ground check (own spherecast; never FloorMaterial)

-- Returns the raw contact, the feet gap (nil without floor) and the floor normal.
local function probeGround(c: CharCtx, now: number, vy: number): (boolean, number?, Vector3)
	local cfg = Movement.Ground
	local root = c.root
	local half = root.Size.Y / 2
	local hip = c.humanoid.HipHeight
	local drop = if now < hipDropUntil then hipDrop else 0
	local tolerance = MovementMath.GroundTolerance(cfg.SnapTolerance, drop)
	local radius = math.clamp(math.min(root.Size.X, root.Size.Z) * 0.45, 0.1, cfg.ProbeRadius)
	local length = math.max(half + hip + tolerance + cfg.ProbeExtra - radius, 0.1)
	local origin = root.Position
	local down = Vector3.new(0, -length, 0)

	local function judge(hit: RaycastResult?): (boolean, number?)
		if not hit then
			return false, nil
		end
		local gap = MovementMath.FeetGap(origin.Y, half, hip, hit.Position.Y)
		return MovementMath.IsGroundContact(gap, hit.Normal.Y, tolerance, cfg.MaxSlopeDeg, vy, cfg), gap
	end

	local sphereHit = Workspace:Spherecast(origin, radius, down, solidParams)
	local ok, gap = judge(sphereHit)
	if ok then
		-- Slope comes from the floor straight below: a sphere touching an edge reports a sideways normal.
		local below = Workspace:Raycast(origin, Vector3.new(0, -(length + radius), 0), solidParams)
		local normal = if below and below.Normal.Y > 0.5 then below.Normal else Vector3.yAxis
		return true, gap, normal
	end
	-- A sphere on a step edge reports a sideways normal; the floor straight below decides then.
	local rayHit = Workspace:Raycast(origin, Vector3.new(0, -(length + radius), 0), solidParams)
	local rayOk, rayGap = judge(rayHit)
	if rayOk then
		return true, rayGap, (rayHit :: RaycastResult).Normal
	end
	return false, gap or rayGap, Vector3.yAxis
end

-- Leaves the ground now (jumps, launches): no ungrounded grace, contacts ignored while rising.
local function forceAir(now: number)
	MovementMath.ForceAir(groundFilter, now, Movement.Ground.JumpHold)
	grounded = false
end

------------------------------------------------------------------------------------------------------
-- Vertical assist (wallrun anti-gravity, release float, fall drag). Physics force, frame-rate independent.

local function stopFloat()
	floatEndsAt = 0
end

local function updateVerticalAssist(c: CharCtx, now: number)
	local g = Workspace.Gravity
	local lift = c.lift
	if grounded or MovementController.Grapple.Phase == "Attached" or g <= 0 then
		lift.Enabled = false
		return
	end
	local vy = c.root.AssemblyLinearVelocity.Y
	local scale = MovementMath.GravityScale(
		wallPart ~= nil,
		floatEndsAt - now,
		vy,
		Movement.Wallrun.GravityScale,
		Movement.Grapple
	)
	local drag = MovementMath.FallDrag(vy, Movement.Fall)
	local up = c.root.AssemblyMass * MovementMath.LiftAccel(g, scale, drag)
	if up < 1e-3 then
		lift.Enabled = false
	else
		lift.Force = Vector3.new(0, up, 0)
		lift.Enabled = true
	end
end

------------------------------------------------------------------------------------------------------
-- Horizontal mover

local function setMoverOff(c: CharCtx)
	c.mover.Enabled = false
	moverActive = false
	moverTarget = Vector3.zero
end

-- Drives the root toward `target` (horizontal). The Humanoid gets the same velocity as WalkSpeed + Move
-- so its own controller agrees with the mover and Animate plays the matching run animation.
local function driveMover(c: CharCtx, target: Vector3)
	local mover = c.mover
	mover.MaxForce = c.root.AssemblyMass * Movement.Mover.MaxAccel
	mover.PlaneVelocity = Vector2.new(target.X, target.Z)
	mover.Enabled = true
	moverActive = true
	moverTarget = target
	prevActual = frameActual
	local speed = target.Magnitude
	c.humanoid.WalkSpeed = speed
	if speed > 0.5 then
		c.humanoid:Move(target / speed, false)
	else
		c.humanoid:Move(Vector3.zero, false)
	end
end

-- Advances the ground / air model by dt and returns the new velocity and the mover target (half a frame
-- ahead, so a target held for one frame matches the model's average over that frame).
local function stepPlanar(
	input: Vector3,
	p: MovementMath.PlanarParams,
	dt: number,
	frameDt: number
): (Vector3, Vector3)
	local x, z = MovementMath.StepPlanar(vel.X, vel.Z, input.X, input.Z, p, dt)
	local nv = Vector3.new(x, 0, z)
	local tx, tz = MovementMath.StepPlanar(x, z, input.X, input.Z, p, frameDt * 0.5)
	return nv, Vector3.new(tx, 0, tz)
end

------------------------------------------------------------------------------------------------------
-- Low stance and standing clearance

-- Feet to head top of the standing character (nil if it cannot be measured).
local function measureStandHeight(c: CharCtx): number?
	local head = c.character:FindFirstChild("Head")
	if not head or not head:IsA("BasePart") then
		return nil
	end
	local root = c.root
	local feetY = root.Position.Y - root.Size.Y / 2 - c.humanoid.HipHeight
	local height = head.Position.Y + head.Size.Y / 2 - feetY
	if height < 2 or height > 20 then
		return nil -- mid-load or ragdolled; keep the previous value
	end
	return height
end

local function refreshStandClearance(c: CharCtx)
	if low then
		return -- only measure while standing
	end
	local measured = measureStandHeight(c)
	if measured then
		c.standClearance = math.max(Movement.Slide.StandClearance, measured + Movement.Slide.StandMargin)
	end
end

local function canStand(c: CharCtx): boolean
	local root = c.root
	local feetY = root.Position.Y - root.Size.Y / 2 - c.humanoid.HipHeight
	local startHeight = 0.5
	local rotation = root.CFrame - root.CFrame.Position
	local origin = CFrame.new(root.Position.X, feetY + startHeight, root.Position.Z) * rotation
	local size = Vector3.new(root.Size.X * 0.9, 0.2, math.max(root.Size.Z, 1) * 0.9)
	local distance = c.standClearance - startHeight - 0.1
	return Workspace:Blockcast(origin, size, Vector3.new(0, distance, 0), solidParams) == nil
end

local function setJumpBlocked(c: CharCtx, blocked: boolean)
	if blocked == jumpBlocked then
		return
	end
	jumpBlocked = blocked
	c.humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, not blocked)
end

local function setLow(c: CharCtx, on: boolean, now: number)
	if on == low then
		return
	end
	if on then
		refreshStandClearance(c) -- still standing: the real height of this (scaled) body
		c.defaultHipHeight = c.humanoid.HipHeight -- picks up a late rescale of the body
	end
	low = on
	if on then
		local lowHip = Movement.Slide.LowHipHeight
		-- The root now settles lower; the ground check tolerates the drop for a moment.
		hipDrop = math.max(c.defaultHipHeight - lowHip, 0)
		hipDropUntil = now + Movement.Ground.HipDropWindow
		c.humanoid.HipHeight = lowHip
		local v = c.root.AssemblyLinearVelocity
		c.root.AssemblyLinearVelocity = Vector3.new(v.X, math.min(v.Y, -Movement.Slide.StanceDropSpeed), v.Z)
		if not lowGroupReady then
			local ok, registered = pcall(function()
				return PhysicsService:IsCollisionGroupRegistered(LOW_COLLISION_GROUP)
			end)
			lowGroupReady = ok and registered == true
		end
		if lowGroupReady then
			for _, d in c.character:GetDescendants() do
				if d:IsA("BasePart") and d ~= c.root and not CollectionService:HasTag(d, Tags.Cosmetic) then
					c.lowParts[d] = d.CollisionGroup
					d.CollisionGroup = LOW_COLLISION_GROUP
				end
			end
		end
	else
		hipDropUntil = 0
		c.humanoid.HipHeight = c.defaultHipHeight
		for part, group in c.lowParts do
			if part.Parent then
				part.CollisionGroup = group
			end
		end
		table.clear(c.lowParts)
		setJumpBlocked(c, false)
	end
end

------------------------------------------------------------------------------------------------------
-- Jump (buffer, coyote time)

-- Launches a normal jump now (ground jump, slide jump, coyote jump or buffered jump on landing).
local function doJump(c: CharCtx, now: number)
	local v = c.root.AssemblyLinearVelocity
	c.root.AssemblyLinearVelocity = Vector3.new(v.X, jumpSpeed(), v.Z)
	c.humanoid:ChangeState(Enum.HumanoidStateType.Jumping) -- animation state; same JumpPower
	airJumpAvailable = false
	jumpPressedAt = nil
	forceAir(now)
	wasGrounded = false
	leftGroundAt = now
	crouching = false
end

------------------------------------------------------------------------------------------------------
-- Slide

-- Starts a slide if fast enough. Returns true if it started.
local function startSlide(c: CharCtx, now: number, entrySpeed: number, dir: Vector3): boolean
	local speed = MovementMath.SlideEntrySpeed(entrySpeed, Movement.Slide, Movement.Momentum.MaxCarriedSpeed)
	if not speed then
		return false
	end
	sliding = true
	crouching = false
	slideQueuedAt = nil
	slideStartedAt = now
	slideDir = dir
	slideSpeed = speed
	setLow(c, true, now)
	setHorizontalNow(c, dir * speed, nil) -- the boost is immediate
	setState("Slide")
	return true
end

-- Ends the slide motion (its speed carries on in the ground / air model). Stands up if there is room,
-- otherwise stays crouched (grounded only).
local function endSlide(c: CharCtx, now: number, onGround: boolean)
	if not sliding then
		return
	end
	sliding = false
	lastSlideEndedAt = now
	-- Catch the slide up to now (a jump or C between frames must not carry a one-frame-old speed).
	local elapsed = math.clamp(os.clock() - modelTime, 0, Movement.MaxStepDt)
	slideSpeed = MovementMath.StepSlide(
		slideSpeed,
		slideDir.X,
		slideDir.Z,
		0,
		0,
		0,
		Movement.Slide,
		Movement.Momentum.MaxCarriedSpeed,
		elapsed
	)
	modelTime = os.clock()
	vel = slideDir * slideSpeed
	if canStand(c) then
		setLow(c, false, now)
	elseif onGround then
		crouching = true
	end
end

------------------------------------------------------------------------------------------------------
-- Wallrun

local function isWallRunPart(inst: Instance): boolean
	return inst:IsA("BasePart") and CollectionService:HasTag(inst, Tags.WallRun)
end

local function startWallrun(
	c: CharCtx,
	now: number,
	part: BasePart,
	normal: Vector3,
	tangent: Vector3,
	along: number
)
	local v = c.root.AssemblyLinearVelocity
	wallPart = part
	wallNormal = normal
	wallStartedAt = now
	wallrunsThisAir += 1
	airJumpAvailable = false
	stopFloat()
	local speed = math.min(math.max(along, Movement.Wallrun.MinSpeed), Movement.Momentum.MaxCarriedSpeed)
	local vy = math.clamp(v.Y, Movement.Wallrun.EntryMinRise, Movement.Wallrun.EntryMaxRise)
	setHorizontalNow(c, tangent * speed, vy)
	-- The anti-gravity itself comes from updateVerticalAssist (wallPart is set) later this frame.
	setState("WallRun")
end

local function endWallrun(now: number)
	if not wallPart then
		return
	end
	lastWallPart = wallPart
	lastWallNormal = wallNormal
	lastWallLeftAt = now
	wallPart = nil
end

local function tryStartWallrun(c: CharCtx, now: number, input: Vector3): boolean
	local cfg = Movement.Wallrun
	if not cfg.Enabled or wallrunsThisAir >= cfg.MaxPerAirtime then
		return false
	end
	local root = c.root
	local hVel = vel
	if hVel.Magnitude < cfg.MinSpeed then
		return false
	end
	-- Feet high enough above the floor
	local downLength = root.Size.Y / 2 + c.humanoid.HipHeight + cfg.MinHeight
	if Workspace:Raycast(root.Position, Vector3.new(0, -downLength, 0), solidParams) then
		return false
	end
	local side = hVel.Unit:Cross(Vector3.yAxis)
	local reach = root.Size.X / 2 + cfg.DetectDistance
	for _, dir in { side, -side } do
		local hit = Workspace:Raycast(root.Position, dir * reach, excludeParams)
		if
			hit
			and isWallRunPart(hit.Instance)
			and math.abs(hit.Normal.Y) < 0.3
			and hit.Instance ~= lastWallPart
		then
			local normal = unitOr(horizontal(hit.Normal), Vector3.zero)
			local along = hVel - normal * hVel:Dot(normal)
			if
				normal.Magnitude > 0
				and along.Magnitude >= cfg.MinSpeed
				and input:Dot(normal) <= cfg.AwayInputDot
			then
				startWallrun(c, now, hit.Instance :: BasePart, normal, along.Unit, along.Magnitude)
				return true
			end
		end
	end
	return false
end

local function wallJump(c: CharCtx, now: number, normal: Vector3)
	local cfg = Movement.Wallrun
	local along = vel - normal * vel:Dot(normal)
	endWallrun(now)
	lastWallLeftAt = -math.huge -- consume coyote time
	airJumpAvailable = false
	jumpPressedAt = nil
	local h = along + normal * cfg.WallJumpAwaySpeed
	if h.Magnitude > Movement.Momentum.MaxCarriedSpeed then
		h = h.Unit * Movement.Momentum.MaxCarriedSpeed
	end
	setHorizontalNow(c, h, wallJumpSpeed())
	forceAir(now)
	setState("Air")
end

-- Returns true if a wall jump happened.
local function tryWallJump(): boolean
	local c = ctx
	if not c or MovementController.Grapple.Phase == "Attached" then
		return false
	end
	local now = os.clock()
	if wallPart then
		wallJump(c, now, wallNormal)
		return true
	elseif lastWallPart and now - lastWallLeftAt <= Movement.Wallrun.WallJumpCoyoteTime and not grounded then
		wallJump(c, now, lastWallNormal)
		return true
	end
	return false
end

------------------------------------------------------------------------------------------------------
-- Grapple

local function anchorUsable(anchor: BasePart?): boolean
	return anchor ~= nil
		and anchor.CanQuery
		and anchor:IsDescendantOf(Workspace)
		and CollectionService:HasTag(anchor, Tags.GrappleAnchor)
end

local function hasLineOfSight(from: Vector3, anchor: BasePart, point: Vector3): boolean
	local result = Workspace:Raycast(from, point - from, excludeParams)
	if not result then
		return true
	end
	return result.Instance == anchor
		or result.Instance:IsDescendantOf(anchor)
		or (result.Position - point).Magnitude < 1
end

local function computeTarget(): (BasePart?, Vector3?)
	local c = ctx
	local camera = Workspace.CurrentCamera
	if not c or not camera or not Movement.Grapple.Enabled then
		return nil, nil
	end
	refreshParams(false)
	local camPos = camera.CFrame.Position
	local look = camera.CFrame.LookVector
	local minDot = math.cos(math.rad(Movement.Grapple.AimConeDegrees))
	local candidates: { { part: BasePart, dot: number } } = {}
	for _, inst in CollectionService:GetTagged(Tags.GrappleAnchor) do
		if inst:IsA("BasePart") and anchorUsable(inst) then
			local point = inst.Position
			if (point - c.root.Position).Magnitude <= Movement.Grapple.MaxRange then
				local toPoint = point - camPos
				local d = toPoint.Magnitude
				if d > 1e-3 then
					local dot = look:Dot(toPoint / d)
					if dot >= minDot then
						table.insert(candidates, { part = inst, dot = dot })
					end
				end
			end
		end
	end
	table.sort(candidates, function(a, b)
		return a.dot > b.dot
	end)
	for _, candidate in candidates do
		if hasLineOfSight(camPos, candidate.part, candidate.part.Position) then
			return candidate.part, candidate.part.Position
		end
	end
	return nil, nil
end

local function beginRetract(now: number)
	retractStartedAt = now
	setPhase("Retracting")
end

local function resetGrappleToIdle()
	MovementController.Grapple.Anchor = nil
	MovementController.Grapple.Point = nil
	lineBlockedSince = nil
	setPhase("Idle")
end

-- Pull endings that leave the player flying and earn the release float.
local FLOAT_REASONS: { [string]: boolean } = { Released = true, Timeout = true, LostAnchor = true }

-- Ends an attached pull for any reason. Sends exactly one "Release" per "Attach".
local function endPull(c: CharCtx, now: number, reason: GrappleEndReason)
	if MovementController.Grapple.Phase ~= "Attached" then
		return
	end
	c.pull.Enabled = false
	c.align.Enabled = false
	local hum = c.humanoid
	local alive = hum.Health > 0
	if alive and hum:GetState() == Enum.HumanoidStateType.Physics then
		hum:ChangeState(Enum.HumanoidStateType.Freefall)
	end
	-- The release speed carries straight into the air model (no cut, no lag).
	local hVel = horizontal(c.root.AssemblyLinearVelocity)
	if hVel.Magnitude > Movement.Momentum.MaxCarriedSpeed then
		hVel = hVel.Unit * Movement.Momentum.MaxCarriedSpeed
	end
	vel = hVel
	modelTime = os.clock()
	moverActive = false
	wasGrounded = false
	grounded = false
	airJumpAvailable = false
	lastAirY = c.root.Position.Y
	lastAirVy = c.root.AssemblyLinearVelocity.Y
	lastEndReason = reason
	MovementController.Grapple.ReleasedAt = now
	MovementController.Grapple.CooldownEndsAt = now + Movement.Grapple.Cooldown
	if alive and FLOAT_REASONS[reason] and now - attachedAt >= Movement.Grapple.ReleaseFloatMinPull then
		floatEndsAt = now + Movement.Grapple.ReleaseFloatTime
	else
		stopFloat()
	end
	if attachReported then
		attachReported = false
		if grappleNet then
			grappleNet:FireServer("Release")
		end
	end
	beginRetract(now)
end

local function attach(c: CharCtx, now: number, anchor: BasePart)
	-- One mover: stop slide / wallrun / float and the horizontal mover before the pull takes over.
	if sliding then
		endSlide(c, now, false)
	end
	crouching = false
	endWallrun(now)
	stopFloat()
	airJumpAvailable = false
	jumpPressedAt = nil
	c.lift.Enabled = false
	setMoverOff(c)
	local point = anchor.Position
	MovementController.Grapple.Anchor = anchor
	MovementController.Grapple.Point = point
	attachedAt = now
	lineBlockedSince = nil
	c.humanoid:ChangeState(Enum.HumanoidStateType.Physics)
	c.pull.MaxForce = c.root.AssemblyMass * (Movement.Grapple.PullAccel + Workspace.Gravity)
	c.pull.VectorVelocity = c.root.AssemblyLinearVelocity
	c.pull.Enabled = true
	local camera = Workspace.CurrentCamera
	local look = if camera then camera.CFrame.LookVector else c.root.CFrame.LookVector
	c.align.CFrame = CFrame.lookAt(Vector3.zero, unitOr(horizontal(look), Vector3.new(0, 0, -1)))
	c.align.Enabled = true
	attachReported = true -- before the signals: a listener ending the pull still sends the one Release
	if grappleNet then
		grappleNet:FireServer("Attach", anchor, point)
	end
	setPhase("Attached")
	setState("Grapple")
end

local function updatePull(c: CharCtx, now: number, dt: number)
	local cfg = Movement.Grapple
	local anchor = MovementController.Grapple.Anchor
	if not anchor or not anchorUsable(anchor) then
		endPull(c, now, "LostAnchor")
		return
	end
	local point = anchor.Position
	MovementController.Grapple.Point = point
	local rootPos = c.root.Position
	local toPoint = point - rootPos
	local dist = toPoint.Magnitude
	if dist > cfg.MaxRange + cfg.BreakSlack then
		endPull(c, now, "LostAnchor")
		return
	end
	if hasLineOfSight(rootPos, anchor, point) then
		lineBlockedSince = nil
	else
		local since = lineBlockedSince or now
		lineBlockedSince = since
		if now - since > cfg.LineBlockGrace then
			endPull(c, now, "LostAnchor")
			return
		end
	end
	if now - attachedAt >= cfg.MaxPullTime then
		endPull(c, now, "Timeout")
		return
	end

	-- Arrival (Build 02 frame-rate fix, unchanged). The target velocity is only refreshed once per frame:
	--  - braking profile: never faster than PullAccel * ArriveBrakeFactor can stop within the distance
	--    left after one more frame of travel,
	--  - the ease zone covers at least ArriveFrames frames of travel,
	--  - the target never asks to pass the point before the next refresh.
	local closing = math.max(c.root.AssemblyLinearVelocity:Dot(unitOr(toPoint, Vector3.zero)), 0)
	local speed = cfg.PullSpeed
	if cfg.ArriveBrakeFactor > 0 then
		local brakeDistance = math.max(dist - closing * dt, 0)
		speed = math.min(speed, math.sqrt(2 * cfg.PullAccel * cfg.ArriveBrakeFactor * brakeDistance))
	end
	local easeDistance = math.max(cfg.ArriveDistance, closing * dt * cfg.ArriveFrames)
	if dist < easeDistance then
		speed = math.min(speed, cfg.PullSpeed * math.max(dist / easeDistance, 0.15))
	end
	speed = math.min(speed, dist / math.max(dt, 1 / 240))
	local desired = unitOr(toPoint, Vector3.zero) * speed + cameraInput() * cfg.SteerSpeed
	local cap = cfg.PullSpeed * cfg.MaxPullSpeedFactor
	if desired.Magnitude > cap then
		desired = desired.Unit * cap
	end
	c.pull.MaxForce = c.root.AssemblyMass * (cfg.PullAccel + Workspace.Gravity)
	c.pull.VectorVelocity = desired

	local camera = Workspace.CurrentCamera
	local look = if camera then camera.CFrame.LookVector else c.root.CFrame.LookVector
	c.align.CFrame = CFrame.lookAt(Vector3.zero, unitOr(horizontal(look), Vector3.new(0, 0, -1)))
end

local function updateGrapple(c: CharCtx, now: number, dt: number)
	local g = MovementController.Grapple
	if g.Phase == "Deploying" then
		local anchor = g.Anchor
		if not anchorUsable(anchor) then
			beginRetract(now)
		elseif now - deployStartedAt >= Movement.Grapple.DeployTime then
			local a = anchor :: BasePart
			local camera = Workspace.CurrentCamera
			local from = if camera then camera.CFrame.Position else c.root.Position
			local inRange = (a.Position - c.root.Position).Magnitude <= Movement.Grapple.MaxRange
			if grappleHeld and inRange and hasLineOfSight(from, a, a.Position) then
				attach(c, now, a)
			else
				beginRetract(now)
			end
		else
			g.Point = (anchor :: BasePart).Position
		end
	elseif g.Phase == "Attached" then
		updatePull(c, now, dt)
	elseif g.Phase == "Retracting" then
		if now - retractStartedAt >= Movement.Grapple.RetractTime then
			resetGrappleToIdle()
		end
	end
end

------------------------------------------------------------------------------------------------------
-- Per-mode updates. Each returns the mover target; `vel` holds the model velocity afterwards.

local function updateAir(input: Vector3, dt: number, frameDt: number): Vector3
	local p = MovementMath.AirParams(Movement, isSprinting() and input.Magnitude > 0.1)
	local nv, target = stepPlanar(input, p, dt, frameDt)
	vel = nv
	return target
end

local function updateGround(input: Vector3, dt: number, frameDt: number): Vector3
	local sprint = isSprinting() and input.Magnitude > 0.1
	local p = MovementMath.GroundParams(Movement, sprint and not crouching, crouching)
	local nv, target = stepPlanar(input, p, dt, frameDt)
	vel = nv
	setState(if crouching then "Slide" elseif sprint then "Sprint" else "Ground")
	return target
end

-- Returns the mover target, or nil if the wallrun ended (the caller continues in the air model).
local function updateWallrun(c: CharCtx, now: number, dt: number, frameDt: number, input: Vector3): Vector3?
	local cfg = Movement.Wallrun
	local root = c.root
	local reach = root.Size.X / 2 + cfg.DetectDistance + 0.5
	local hit = Workspace:Raycast(root.Position, -wallNormal * reach, excludeParams)
	local valid = hit ~= nil and isWallRunPart(hit.Instance) and math.abs(hit.Normal.Y) < 0.3
	local speed = (vel - wallNormal * vel:Dot(wallNormal)).Magnitude
	if
		not valid
		or now - wallStartedAt >= cfg.MaxDuration
		or input:Dot(wallNormal) > cfg.AwayInputDot
		or speed < cfg.MinSpeed * 0.7
	then
		endWallrun(now)
		return nil
	end
	local h = hit :: RaycastResult
	wallPart = h.Instance :: BasePart
	wallNormal = unitOr(horizontal(h.Normal), wallNormal)
	local tangent = vel - wallNormal * vel:Dot(wallNormal)
	if tangent.Magnitude < 0.1 then
		endWallrun(now)
		return nil
	end
	local dir = tangent.Unit
	local decel = Movement.Momentum.AirDecel
	local newSpeed = math.max(speed - decel * dt, 0)
	vel = dir * newSpeed
	setState("WallRun")
	local ahead = math.max(newSpeed - decel * frameDt * 0.5, 0)
	return dir * ahead - wallNormal * cfg.StickSpeed
end

-- Returns the mover target, or nil if the slide ended (the caller continues with ground / air).
local function updateSlide(c: CharCtx, now: number, frameDt: number, input: Vector3): Vector3?
	local cfg = Movement.Slide
	if not grounded then
		endSlide(c, now, false) -- catches the slide up to now
		return nil
	end
	if now - slideStartedAt >= cfg.Duration then
		endSlide(c, now, true)
		return nil
	end
	local dt = takeModelDt(frameDt)
	if bumped then
		-- Hit something: continue from the real velocity (never faster than before).
		slideSpeed = math.min(slideSpeed, math.max(vel.Magnitude, cfg.CrouchSpeed))
		slideDir = unitOr(vel, slideDir)
	end
	local maxCarried = Movement.Momentum.MaxCarriedSpeed
	local slope = MovementMath.SlopeAccel(
		groundNormal.X,
		groundNormal.Y,
		groundNormal.Z,
		slideDir.X,
		slideDir.Z,
		Workspace.Gravity
	)
	local s, dx, dz = MovementMath.StepSlide(
		slideSpeed,
		slideDir.X,
		slideDir.Z,
		input.X,
		input.Z,
		slope,
		cfg,
		maxCarried,
		dt
	)
	slideSpeed = s
	slideDir = Vector3.new(dx, 0, dz)
	vel = slideDir * slideSpeed
	setState("Slide")
	local ts, tx, tz =
		MovementMath.StepSlide(s, dx, dz, input.X, input.Z, slope, cfg, maxCarried, frameDt * 0.5)
	return Vector3.new(tx, 0, tz) * ts
end

local function sendStateIfDue(now: number)
	if not pendingStateSend or now - lastStateSentAt < Movement.StateSendInterval then
		return
	end
	pendingStateSend = false
	local s = MovementController.State
	if s == lastSentState then
		return
	end
	lastSentState = s
	lastStateSentAt = now
	if stateNet then
		stateNet:FireServer(s)
	end
end

-- Landing (first grounded frame after being airborne). At low frame rates this runs up to one frame
-- after the real touchdown, so the impact speed is estimated from the last airborne sample and the drop
-- since then, and input windows include this frame's dt. Horizontal speed is kept (the ground model
-- bleeds any excess off smoothly).
local function onLanded(c: CharCtx, now: number, dt: number)
	wallrunsThisAir = 0
	endWallrun(now)
	lastWallPart = nil
	stopFloat()

	local g = Workspace.Gravity
	local drop = lastAirY - c.root.Position.Y
	local down = math.max(-lastAirVy, 0)
	local impact = math.sqrt(math.max(lastAirVy * lastAirVy + 2 * g * drop, 0))
	impact = math.min(impact, math.max(Movement.Fall.TerminalSpeed, down))
	if lastAirVy > 0 and drop < 0 then
		impact = 0 -- landed on something while still rising
	end

	local pressed = jumpPressedAt
	jumpPressedAt = nil
	local queued = slideQueuedAt
	slideQueuedAt = nil
	local jumpHeld = InputController ~= nil and InputController.IsDown("Jump")
	if pressed and now - pressed <= Movement.Jump.BufferTime + dt and not jumpHeld and not jumpBlocked then
		-- Buffered jump (a held Space is already handled by the Humanoid's own auto-jump).
		doJump(c, now)
	elseif queued and now - queued <= Movement.Slide.BufferTime + dt and Movement.Slide.Enabled then
		local hVel = horizontal(c.root.AssemblyLinearVelocity)
		local entry = math.max(hVel.Magnitude, vel.Magnitude)
		startSlide(c, now, entry, unitOr(vel, unitOr(hVel, horizontal(c.root.CFrame.LookVector))))
	end

	MovementController.Landed:Fire(impact)
end

local function step(rawDt: number)
	frameId += 1
	local now = os.clock()
	local c = ctx
	if not c then
		sendStateIfDue(now)
		return
	end
	local dt = math.clamp(rawDt, 0, Movement.MaxStepDt)
	refreshParams(false)

	updateGrapple(c, now, dt)

	if MovementController.Grapple.Phase == "Attached" then
		-- The pull owns the root; the next contact after it is a real landing.
		setMoverOff(c)
		groundFilter.grounded = false
		groundFilter.lostAt = nil
		grounded = false
		wasGrounded = false
	else
		local input = worldInput()
		local v3 = c.root.AssemblyLinearVelocity
		local actual = horizontal(v3)
		frameActual = actual

		-- 1. Reconcile the model with what physics did since the last target (collisions).
		bumped = false
		if moverActive then
			local x, z, b = MovementMath.Reconcile(
				vel.X,
				vel.Z,
				actual.X,
				actual.Z,
				prevActual.X,
				prevActual.Z,
				moverTarget.X,
				moverTarget.Z,
				Movement.Mover.MaxAccel,
				rawDt,
				Movement.Mover.ReconcileTolerance
			)
			vel = Vector3.new(x, 0, z)
			bumped = b
		else
			vel = actual
		end

		-- 2. Ground.
		local raw, gap, normal = probeGround(c, now, v3.Y)
		rawGrounded = raw
		groundGap = gap
		groundNormal = normal
		grounded = MovementMath.UpdateGroundFilter(groundFilter, raw, v3.Y, now, Movement.Ground)
		if grounded then
			airJumpAvailable = true -- before onLanded: a buffered jump there spends it again
		end
		if grounded and not wasGrounded then
			wasGrounded = true
			onLanded(c, now, dt)
		elseif not grounded and wasGrounded then
			wasGrounded = false
			crouching = false
			leftGroundAt = groundFilter.leftAt -- coyote time counts from the real loss of contact
		end

		-- 3. One mode drives the mover. Each mode integrates the model over takeModelDt(dt): the time since
		-- the model was last advanced (the previous step, a velocity write or a slide catch-up earlier this
		-- frame), so nothing is integrated twice and a boost starts at full speed. Targets look half a
		-- frame ahead.
		local target: Vector3? = nil
		if wallPart then
			if grounded then
				endWallrun(now)
			else
				target = updateWallrun(c, now, takeModelDt(dt), dt, input)
			end
		end
		if not target and sliding then
			target = updateSlide(c, now, dt, input)
		end
		if not target then
			if grounded then
				target = updateGround(input, takeModelDt(dt), dt)
			elseif not wallPart and tryStartWallrun(c, now, input) then
				target = updateWallrun(c, now, takeModelDt(dt), dt, input)
			end
			if not target then
				target = updateAir(input, takeModelDt(dt), dt)
				setState("Air")
			end
		end
		driveMover(c, target :: Vector3)

		-- 4. Stand up as soon as there is room; never jump into a low ceiling.
		if low and not sliding then
			if canStand(c) then
				setLow(c, false, now)
				crouching = false
			else
				setJumpBlocked(c, true)
			end
		elseif low and sliding then
			setJumpBlocked(c, not canStand(c))
		end
	end

	if not grounded then
		lastAirY = c.root.Position.Y
		lastAirVy = c.root.AssemblyLinearVelocity.Y
	end
	updateVerticalAssist(c, now)

	sendStateIfDue(now)
end

------------------------------------------------------------------------------------------------------
-- Input handlers

local function onJumpPressed()
	local c = ctx
	if not c or c.humanoid.Health <= 0 or MovementController.Grapple.Phase == "Attached" then
		return
	end
	if tryWallJump() then
		return
	end
	local now = os.clock()
	if grounded then
		-- Our own ground check decides (the Humanoid may still think it is falling into a slide stance).
		if sliding or crouching or low then
			if not canStand(c) then
				return -- under something low: no jump
			end
			if sliding then
				endSlide(c, now, true) -- slide jump: the slide speed carries into the air
			end
			setLow(c, false, now)
		end
		if jumpBlocked then
			return
		end
		doJump(c, now)
		return
	end
	-- Coyote time: walked (or slid) off a ledge and pressed jump a moment later. Not after a jump, wall
	-- jump, wallrun or grapple (airJumpAvailable) and not while already rising.
	local sinceLeft = now - leftGroundAt
	if
		airJumpAvailable
		and not wallPart
		and not jumpBlocked
		and sinceLeft <= Movement.Jump.CoyoteTime
		and c.root.AssemblyLinearVelocity.Y < 1
	then
		if sliding then
			endSlide(c, now, false)
		end
		if low and canStand(c) then
			setLow(c, false, now)
		end
		doJump(c, now)
		return
	end
	jumpPressedAt = now -- buffered until the landing
end

local function onSlidePressed()
	local c = ctx
	if not c or not Movement.Slide.Enabled or MovementController.Grapple.Phase == "Attached" then
		return
	end
	local now = os.clock()
	if wallPart then
		endWallrun(now) -- drop off the wall
		setState("Air")
		return
	end
	if sliding then
		endSlide(c, now, grounded)
		return
	end
	if not grounded then
		slideQueuedAt = now
		return
	end
	if now - lastSlideEndedAt < Movement.Slide.Cooldown then
		return
	end
	local hVel = horizontal(c.root.AssemblyLinearVelocity)
	local entry = math.max(hVel.Magnitude, vel.Magnitude)
	local dir = unitOr(vel, unitOr(hVel, horizontal(c.root.CFrame.LookVector)))
	startSlide(c, now, entry, dir)
end

local function onGrapplePressed()
	grappleHeld = true
	local c = ctx
	local g = MovementController.Grapple
	if not c or not Movement.Grapple.Enabled or c.humanoid.Health <= 0 then
		return
	end
	local now = os.clock()
	if g.Phase ~= "Idle" or now < g.CooldownEndsAt then
		return -- repeated presses during cooldown or retract do nothing
	end
	local anchor, point = computeTarget()
	if not anchor then
		return
	end
	g.Anchor = anchor
	g.Point = point
	deployStartedAt = now
	setPhase("Deploying")
end

local function onGrappleReleased()
	grappleHeld = false
	local c = ctx
	if not c then
		return
	end
	local now = os.clock()
	local phase = MovementController.Grapple.Phase
	if phase == "Attached" then
		endPull(c, now, "Released")
	elseif phase == "Deploying" then
		beginRetract(now) -- never attached: no Attach/Release sent
	end
end

------------------------------------------------------------------------------------------------------
-- Character lifecycle

local function resetModel()
	vel = Vector3.zero
	moverActive = false
	moverTarget = Vector3.zero
	prevActual = Vector3.zero
	frameActual = Vector3.zero
	modelTime = -math.huge
	bumped = false
	groundFilter = MovementMath.NewGroundFilter()
	grounded = true
	rawGrounded = true
	groundGap = nil
	groundNormal = Vector3.yAxis
	hipDropUntil = 0
	wasGrounded = true
end

local function teardown(reason: GrappleEndReason)
	local c = ctx
	if not c then
		return
	end
	local now = os.clock()
	endPull(c, now, reason) -- no-op unless attached; sends the one Release
	resetGrappleToIdle()
	endWallrun(now)
	sliding = false
	crouching = false
	if c.humanoid.Parent then
		setLow(c, false, now)
		setJumpBlocked(c, false)
	end
	for _, conn in c.conns do
		conn:Disconnect()
	end
	table.clear(c.conns)
	c.mover:Destroy()
	c.pull:Destroy()
	c.align:Destroy()
	c.lift:Destroy()
	c.attachment:Destroy()
	ctx = nil

	resetModel()
	low = false
	slideQueuedAt = nil
	lastSlideEndedAt = -math.huge
	wallrunsThisAir = 0
	lastWallPart = nil
	lastWallLeftAt = -math.huge
	jumpBlocked = false
	jumpPressedAt = nil
	airJumpAvailable = true
	leftGroundAt = -math.huge
	lastAirVy = 0
	stopFloat()
	setState("Ground")
end

local function onRecovered()
	local c = ctx
	if not c then
		return
	end
	local now = os.clock()
	endPull(c, now, "Recovered")
	endWallrun(now)
	if sliding then
		endSlide(c, now, true)
	end
	slideQueuedAt = nil
	jumpPressedAt = nil
	stopFloat()
	c.lift.Enabled = false
	setMoverOff(c)
	resetModel()
	c.root.AssemblyLinearVelocity = Vector3.zero
	lastAirY = c.root.Position.Y
	lastAirVy = 0
end

local function setupCharacter(character: Model)
	teardown("RoundReset")
	local humanoidInst = character:WaitForChild("Humanoid", 10)
	local rootInst = character:WaitForChild("HumanoidRootPart", 10)
	if not (humanoidInst and humanoidInst:IsA("Humanoid") and rootInst and rootInst:IsA("BasePart")) then
		warn("[Karton] MovementController: character has no Humanoid / HumanoidRootPart")
		return
	end
	local humanoid = humanoidInst :: Humanoid
	local root = rootInst :: BasePart
	if player.Character ~= character or humanoid.Health <= 0 or ctx ~= nil then
		return -- replaced or died while waiting (or a newer setup already ran)
	end

	humanoid.WalkSpeed = Movement.WalkSpeed

	local attachment = Instance.new("Attachment")
	attachment.Name = "KartonMoverAttachment"
	attachment.Parent = root

	-- The one horizontal mover: planar (X/Z) velocity, force-limited so walls still stop it.
	local mover = Instance.new("LinearVelocity")
	mover.Name = "KartonHorizontalMover"
	mover.Attachment0 = attachment
	mover.RelativeTo = Enum.ActuatorRelativeTo.World
	mover.VelocityConstraintMode = Enum.VelocityConstraintMode.Plane
	mover.PrimaryTangentAxis = Vector3.xAxis
	mover.SecondaryTangentAxis = Vector3.zAxis
	mover.PlaneVelocity = Vector2.zero
	mover.ForceLimitsEnabled = true
	mover.ForceLimitMode = Enum.ForceLimitMode.Magnitude
	mover.MaxForce = 0
	mover.Enabled = false
	mover.Parent = root

	local pull = Instance.new("LinearVelocity")
	pull.Name = "KartonGrapplePull"
	pull.Attachment0 = attachment
	pull.RelativeTo = Enum.ActuatorRelativeTo.World
	pull.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
	pull.ForceLimitsEnabled = true
	pull.ForceLimitMode = Enum.ForceLimitMode.Magnitude
	pull.Enabled = false
	pull.Parent = root

	local align = Instance.new("AlignOrientation")
	align.Name = "KartonGrappleUpright"
	align.Mode = Enum.OrientationAlignmentMode.OneAttachment
	align.Attachment0 = attachment
	align.MaxTorque = math.huge
	align.Responsiveness = 40
	align.Enabled = false
	align.Parent = root

	local lift = Instance.new("VectorForce")
	lift.Name = "KartonVerticalAssist"
	lift.Attachment0 = attachment
	lift.RelativeTo = Enum.ActuatorRelativeTo.World
	lift.ApplyAtCenterOfMass = true
	lift.Force = Vector3.zero
	lift.Enabled = false
	lift.Parent = root

	local c: CharCtx = {
		character = character,
		humanoid = humanoid,
		root = root,
		conns = {},
		attachment = attachment,
		mover = mover,
		pull = pull,
		align = align,
		lift = lift,
		defaultHipHeight = humanoid.HipHeight,
		standClearance = Movement.Slide.StandClearance,
		lowParts = {},
	}
	ctx = c
	resetModel()
	applyJumpPower(c)
	refreshStandClearance(c)
	lastAirY = root.Position.Y
	refreshParams(true)

	table.insert(
		c.conns,
		humanoid.Died:Connect(function()
			if ctx == c then
				teardown("Died")
			end
		end)
	)
	table.insert(
		c.conns,
		humanoid.StateChanged:Connect(function(_old: Enum.HumanoidStateType, new: Enum.HumanoidStateType)
			if new == Enum.HumanoidStateType.Jumping and ctx == c then
				-- The Humanoid's own jump (Space it handled, or held-Space auto-jump): leave the ground now.
				airJumpAvailable = false
				local now = os.clock()
				if grounded then
					forceAir(now)
					wasGrounded = false
					leftGroundAt = now
					crouching = false
				end
			end
		end)
	)
	table.insert(
		c.conns,
		humanoid:GetPropertyChangedSignal("Jump"):Connect(function()
			-- Fallback only: if InputController never saw Space (consumed by the default controls),
			-- a fresh jump request during a wallrun still wall-jumps. The 0.1 s guard stops a Space
			-- held from the ground jump from kicking off the wall instantly.
			local inputSawJump = InputController ~= nil and InputController.IsDown("Jump")
			if humanoid.Jump and not inputSawJump and wallPart and os.clock() - wallStartedAt > 0.1 then
				tryWallJump()
			end
		end)
	)
	table.insert(c.conns, character:GetAttributeChangedSignal(Attributes.RecoveredAt):Connect(onRecovered))
	table.insert(
		c.conns,
		character.AncestryChanged:Connect(function()
			if ctx == c and not character:IsDescendantOf(Workspace) then
				teardown("RoundReset")
			end
		end)
	)
end

------------------------------------------------------------------------------------------------------
-- Public API

-- What the grapple would attach to right now (HUD readiness). Cached per frame.
function MovementController.GetGrappleTarget(): (BasePart?, Vector3?)
	if targetFrameId ~= frameId then
		targetFrameId = frameId
		cachedAnchor, cachedPoint = computeTarget()
	end
	return cachedAnchor, cachedPoint
end

-- Horizontal speed of the local character in studs/s (0 without a character).
function MovementController.GetSpeed(): number
	local c = ctx
	if not c then
		return 0
	end
	return horizontal(c.root.AssemblyLinearVelocity).Magnitude
end

-- Root Y velocity in studs/s (positive = up, 0 without a character).
function MovementController.GetVerticalSpeed(): number
	local c = ctx
	if not c then
		return 0
	end
	return c.root.AssemblyLinearVelocity.Y
end

-- Snapshot for the Studio debug overlay (and anything else that wants to read movement timing).
function MovementController.GetDebugInfo(): DebugInfo
	local now = os.clock()
	local g = MovementController.Grapple
	local releasedAt = g.ReleasedAt
	return {
		State = MovementController.State,
		Speed = MovementController.GetSpeed(),
		VerticalSpeed = MovementController.GetVerticalSpeed(),
		GrapplePhase = g.Phase,
		SinceRelease = if releasedAt then now - releasedAt else nil,
		CooldownLeft = math.max(g.CooldownEndsAt - now, 0),
		LastEndReason = lastEndReason,
		FloatLeft = if ctx then math.max(floatEndsAt - now, 0) else 0,
		Gravity = Workspace.Gravity,
		SprintHeld = sprintHeld,
		ShiftDown = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift),
		MoveInput = getMoveVector().Magnitude,
		HasControls = controls ~= nil,
		WalkSpeed = if ctx then ctx.humanoid.WalkSpeed else 0,
		HasCharacter = ctx ~= nil,
		StepError = lastStepError,
		Grounded = ctx ~= nil and grounded,
		RawGrounded = ctx ~= nil and rawGrounded,
		GroundGap = if ctx then groundGap else nil,
		TargetSpeed = if moverActive then moverTarget.Magnitude else 0,
		MoverActive = moverActive,
		Bumped = bumped,
	}
end

function MovementController.Init(registry: { [string]: any })
	InputController = registry.InputController
end

function MovementController.Start()
	grappleNet = Net.Event("GrappleState")
	stateNet = Net.Event("MovementState")

	-- Find the PlayerModule controls in the background so input and the step bind right away. Until
	-- (or unless) they are found, getMoveVector reads the movement keys directly.
	task.spawn(function()
		local requireAny: any = require -- PlayerModule is a Roblox-provided module (not statically typed)
		local lastError = "PlayerModule not found"
		for _ = 1, 15 do
			local playerScripts = player:FindFirstChildOfClass("PlayerScripts")
			local playerModule = playerScripts and playerScripts:FindFirstChild("PlayerModule")
			if playerModule and playerModule:IsA("ModuleScript") then
				local ok, result = pcall(function()
					return requireAny(playerModule):GetControls()
				end)
				if ok and result ~= nil then
					controls = result
					return
				end
				lastError = tostring(result)
			end
			task.wait(2)
		end
		warn(`[Karton] MovementController: no PlayerModule controls ({lastError}); reading WASD directly`)
	end)

	if InputController then
		InputController.ActionBegan:Connect(function(action: string)
			if action == "Sprint" then
				sprintHeld = true
			elseif action == "Slide" then
				onSlidePressed()
			elseif action == "Jump" then
				onJumpPressed()
			elseif action == "Grapple" then
				onGrapplePressed()
			end
		end)
		InputController.ActionEnded:Connect(function(action: string)
			if action == "Sprint" then
				sprintHeld = false
			elseif action == "Grapple" then
				onGrappleReleased()
			end
		end)
	else
		warn("[Karton] MovementController: InputController missing; no movement input")
	end

	-- MovementService owns Workspace.Gravity; jump speeds follow it (same heights at any gravity).
	Workspace:GetPropertyChangedSignal("Gravity"):Connect(function()
		local c = ctx
		if c then
			applyJumpPower(c)
		end
	end)

	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Input.Value + 1, function(dt: number)
		local ok, err = pcall(step, dt)
		if not ok then
			local message = tostring(err)
			if message ~= lastStepError then
				warn(`[Karton] MovementController step error: {message}`)
			end
			lastStepError = message
		end
	end)

	player.CharacterAdded:Connect(setupCharacter)
	if player.Character then
		task.spawn(setupCharacter, player.Character)
	end
end

return MovementController
