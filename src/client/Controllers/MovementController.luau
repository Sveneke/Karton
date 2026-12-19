--!strict
--[[
	MovementController (owner: karton-movement)

	First-person PC traversal on the local, client-owned character: sprint, slide (with standing
	clearance), jump (with a short jump buffer and coyote time), wallrun, wall jump and the shoulder
	grapple. Tuning: Shared.Config.Movement (TEMP).

	One mover at a time:
	  - Ground, sprint, slide, air and wallrun: the Humanoid is the only horizontal mover. We set
	    WalkSpeed to the carried speed and, while carrying momentum, override Humanoid:Move after the
	    default ControlModule each frame.
	  - Vertical: one upward VectorForce ("vertical assist") is the only vertical helper. It gives the
	    partial anti-gravity of a wallrun or of the post-release float, plus a smooth drag that caps the fall
	    speed (Config Fall.TerminalSpeed). It is a physics force applied on every physics substep, never a
	    per-frame velocity clamp, so it behaves the same at 10 and 60 FPS. Off while grounded or attached.
	  - Grapple pull: Humanoid goes to the Physics state (its controller is off) and one LinearVelocity
	    with an acceleration-limited MaxForce pulls the root; an AlignOrientation keeps it upright, facing
	    the camera yaw. The camera is never locked.
	  Speed changes are rates times dt (dt capped at Movement.MaxStepDt) or physics constraints, never
	  per-frame factors. Timers use os.clock(). Input windows (jump / slide buffer) add the frame's dt
	  because a landing is only seen on the next frame.

	Gravity: MovementService (server) owns Workspace.Gravity. Jump and wall-jump speeds are derived from it
	and the configured heights, and re-derived when it changes.

	Input: InputController actions only (Sprint, Slide, Jump, Grapple), bound once in Start. WASD is read
	from the default PlayerModule ControlModule. Per-character state resets on CharacterAdded / Died.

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
	pull: LinearVelocity,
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

-- Momentum
local carriedSpeed = 0
local heading = Vector3.zero -- horizontal unit vector (or zero)
local momentumSetAt = 0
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
local solidParams = RaycastParams.new() -- same filter, respects CanCollide (standing clearance, floor)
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

-- Rotate horizontal unit vector `from` toward `to` by at most maxAngle radians around Y.
local function turnToward(from: Vector3, to: Vector3, maxAngle: number): Vector3
	if from.Magnitude < 1e-3 then
		return to
	end
	local angle = math.acos(math.clamp(from:Dot(to), -1, 1))
	if angle <= maxAngle then
		return to
	end
	local sign = if from:Cross(to).Y >= 0 then 1 else -1
	return unitOr(CFrame.fromAxisAngle(Vector3.yAxis, sign * maxAngle):VectorToWorldSpace(from), to)
end

-- Grace before "moving much slower than carried speed" counts as a bump. Covers at least a few frames
-- so a low frame rate cannot cut speed off a single stale sample.
local function bumpGrace(dt: number): number
	return math.max(Movement.Momentum.BumpGrace, 2.5 * dt)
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
-- missing (Sven's Build 02 playtest: "controls no", so sprint, slide and steering never saw WASD), the
-- same vector is rebuilt from Humanoid.MoveDirection, which the default controls set every frame
-- before this step runs.
local function getMoveVector(): Vector3
	if controls then
		local ok, v = pcall(function()
			return controls:GetMoveVector()
		end)
		if ok and typeof(v) == "Vector3" then
			return v
		end
	end
	local c = ctx
	local camera = Workspace.CurrentCamera
	if not c or not camera then
		return Vector3.zero
	end
	local dir = c.humanoid.MoveDirection
	if dir.Magnitude < 0.05 then
		return Vector3.zero
	end
	local look = camera.CFrame.LookVector
	local flatLook = Vector3.new(look.X, 0, look.Z)
	if flatLook.Magnitude < 1e-3 then
		return Vector3.zero
	end
	flatLook = flatLook.Unit
	local right = flatLook:Cross(Vector3.yAxis)
	return Vector3.new(dir:Dot(right), 0, -dir:Dot(flatLook))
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

local function baseSpeed(input: Vector3): number
	if isSprinting() and input.Magnitude > 0.1 then
		return Movement.SprintSpeed
	end
	return Movement.WalkSpeed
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

local function isGrounded(c: CharCtx): boolean
	if c.humanoid.FloorMaterial == Enum.Material.Air then
		return false
	end
	local st = c.humanoid:GetState()
	return st ~= Enum.HumanoidStateType.Jumping
		and st ~= Enum.HumanoidStateType.Freefall
		and st ~= Enum.HumanoidStateType.Physics
end

local function applyJumpPower(c: CharCtx)
	c.humanoid.UseJumpPower = true
	c.humanoid.JumpPower = jumpSpeed()
end

------------------------------------------------------------------------------------------------------
-- Vertical assist (wallrun anti-gravity, release float, fall drag). Physics force, frame-rate independent.

local function stopFloat()
	floatEndsAt = 0
end

local function updateVerticalAssist(c: CharCtx, now: number, grounded: boolean)
	local g = Workspace.Gravity
	local lift = c.lift
	if grounded or MovementController.Grapple.Phase == "Attached" or g <= 0 then
		lift.Enabled = false
		return
	end
	local vy = c.root.AssemblyLinearVelocity.Y
	local gcfg = Movement.Grapple

	-- Fraction of gravity felt this frame.
	local scale = 1
	if wallPart then
		scale = Movement.Wallrun.GravityScale
	elseif now < floatEndsAt and vy <= gcfg.ReleaseFloatMaxRise then
		-- Ease from ReleaseFloatGravityScale back to 1 over the window (no sudden drop at the end).
		local t = 1 - math.clamp((floatEndsAt - now) / math.max(gcfg.ReleaseFloatTime, 1e-3), 0, 1)
		scale = gcfg.ReleaseFloatGravityScale + (1 - gcfg.ReleaseFloatGravityScale) * t * t
	end

	-- Smooth drag: 0 below DragStartSpeed, cancels the felt gravity at TerminalSpeed, slows back down
	-- above it. A continuous function of velocity keeps it stable when only updated every 100 ms.
	local fall = Movement.Fall
	local drag = 0
	local band = fall.TerminalSpeed - fall.DragStartSpeed
	if fall.TerminalSpeed > 0 and band > 0 then
		drag = math.clamp((-vy - fall.DragStartSpeed) / band, 0, fall.MaxDragFactor)
	end

	local up = c.root.AssemblyMass * g * ((1 - scale) + scale * drag)
	if up < 1e-3 then
		lift.Enabled = false
	else
		lift.Force = Vector3.new(0, up, 0)
		lift.Enabled = true
	end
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

local function setLow(c: CharCtx, on: boolean)
	if on == low then
		return
	end
	if on then
		refreshStandClearance(c) -- still standing: the real height of this (scaled) body
		c.defaultHipHeight = c.humanoid.HipHeight -- picks up a late rescale of the body
	end
	low = on
	if on then
		c.humanoid.HipHeight = Movement.Slide.LowHipHeight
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

-- Launches a normal jump now (coyote jump or buffered jump on landing).
local function doJump(c: CharCtx, now: number)
	local v = c.root.AssemblyLinearVelocity
	c.root.AssemblyLinearVelocity = Vector3.new(v.X, jumpSpeed(), v.Z)
	c.humanoid:ChangeState(Enum.HumanoidStateType.Jumping) -- animation state; same JumpPower
	airJumpAvailable = false
	jumpPressedAt = nil
	momentumSetAt = now
end

------------------------------------------------------------------------------------------------------
-- Slide

local function startSlide(c: CharCtx, now: number, entrySpeed: number, dir: Vector3)
	sliding = true
	crouching = false
	slideQueuedAt = nil
	slideStartedAt = now
	slideDir = dir
	slideSpeed = math.min(entrySpeed + Movement.Slide.InitialBoost, Movement.Momentum.MaxCarriedSpeed)
	setLow(c, true)
	setState("Slide")
end

-- Ends the slide motion. Stands up if there is room, otherwise stays crouched (grounded only).
local function endSlide(c: CharCtx, now: number, grounded: boolean)
	if not sliding then
		return
	end
	sliding = false
	lastSlideEndedAt = now
	carriedSpeed = slideSpeed
	heading = slideDir
	momentumSetAt = now
	if canStand(c) then
		setLow(c, false)
	elseif grounded then
		crouching = true
	end
end

------------------------------------------------------------------------------------------------------
-- Wallrun

local function isWallRunPart(inst: Instance): boolean
	return inst:IsA("BasePart") and CollectionService:HasTag(inst, Tags.WallRun)
end

local function startWallrun(c: CharCtx, now: number, part: BasePart, normal: Vector3, tangent: Vector3)
	local vel = c.root.AssemblyLinearVelocity
	wallPart = part
	wallNormal = normal
	wallStartedAt = now
	wallrunsThisAir += 1
	airJumpAvailable = false
	stopFloat()
	local entrySpeed = math.max(horizontal(vel).Magnitude, Movement.Wallrun.MinSpeed)
	carriedSpeed = math.min(entrySpeed, Movement.Momentum.MaxCarriedSpeed)
	heading = tangent
	momentumSetAt = now
	local vy = math.clamp(vel.Y, Movement.Wallrun.EntryMinRise, Movement.Wallrun.EntryMaxRise)
	c.root.AssemblyLinearVelocity = Vector3.new(vel.X, vy, vel.Z)
	-- The anti-gravity itself comes from updateVerticalAssist (wallPart is set) later this frame.
	setState("WallRun")
end

local function endWallrun(_c: CharCtx, now: number)
	if not wallPart then
		return
	end
	lastWallPart = wallPart
	lastWallNormal = wallNormal
	lastWallLeftAt = now
	wallPart = nil
	momentumSetAt = now
end

local function tryStartWallrun(c: CharCtx, now: number, input: Vector3): boolean
	local cfg = Movement.Wallrun
	if not cfg.Enabled or wallrunsThisAir >= cfg.MaxPerAirtime then
		return false
	end
	local root = c.root
	local hVel = horizontal(root.AssemblyLinearVelocity)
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
		local usable = hit ~= nil
			and isWallRunPart(hit.Instance)
			and math.abs(hit.Normal.Y) < 0.3
			and hit.Instance ~= lastWallPart
		if hit and usable then
			local normal = unitOr(horizontal(hit.Normal), Vector3.zero)
			local along = hVel - normal * hVel:Dot(normal)
			local fastEnough = along.Magnitude >= cfg.MinSpeed
			if normal.Magnitude > 0 and fastEnough and input:Dot(normal) <= cfg.AwayInputDot then
				startWallrun(c, now, hit.Instance :: BasePart, normal, along.Unit)
				return true
			end
		end
	end
	return false
end

local function wallJump(c: CharCtx, now: number, normal: Vector3)
	local cfg = Movement.Wallrun
	endWallrun(c, now)
	lastWallLeftAt = -math.huge -- consume coyote time
	airJumpAvailable = false
	jumpPressedAt = nil
	local h = heading * carriedSpeed + normal * cfg.WallJumpAwaySpeed
	c.root.AssemblyLinearVelocity = Vector3.new(h.X, wallJumpSpeed(), h.Z)
	carriedSpeed = math.min(h.Magnitude, Movement.Momentum.MaxCarriedSpeed)
	heading = unitOr(h, heading)
	momentumSetAt = now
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
	elseif
		lastWallPart
		and now - lastWallLeftAt <= Movement.Wallrun.WallJumpCoyoteTime
		and not isGrounded(c)
	then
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
	local hVel = horizontal(c.root.AssemblyLinearVelocity)
	carriedSpeed = math.min(hVel.Magnitude, Movement.Momentum.MaxCarriedSpeed)
	heading = unitOr(hVel, heading)
	momentumSetAt = now
	wasGrounded = false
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
	-- One mover: stop slide / wallrun / float before the pull takes over.
	if sliding then
		endSlide(c, now, false)
	end
	crouching = false
	endWallrun(c, now)
	stopFloat()
	airJumpAvailable = false
	jumpPressedAt = nil
	c.lift.Enabled = false
	local point = anchor.Position
	MovementController.Grapple.Anchor = anchor
	MovementController.Grapple.Point = point
	attachedAt = now
	lineBlockedSince = nil
	c.humanoid:ChangeState(Enum.HumanoidStateType.Physics)
	c.pull.MaxForce = c.root.AssemblyMass * (Movement.Grapple.PullAccel + Workspace.Gravity)
	c.pull.VectorVelocity = c.root.AssemblyLinearVelocity
	c.pull.Enabled = true
	c.align.Enabled = true
	setPhase("Attached")
	setState("Grapple")
	attachReported = true
	if grappleNet then
		grappleNet:FireServer("Attach", anchor, point)
	end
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

	-- Arrival. The target velocity is only refreshed once per frame (every 100 ms at 10 FPS), so:
	--  - braking profile: never faster than the speed PullAccel * ArriveBrakeFactor can stop within the
	--    distance left after one more frame of travel (the pull is acceleration-limited, so without this
	--    it overshoots the anchor even at 60 FPS),
	--  - the ease zone covers at least ArriveFrames frames of travel,
	--  - the target never asks to pass the point before the next refresh.
	-- Simulated at 60/30/15/10 FPS: no overshoot, settles in about 1 s at every rate.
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
-- Per-frame update

local function updateAir(c: CharCtx, now: number, dt: number, input: Vector3, hSpeed: number)
	local m = Movement.Momentum
	local base = baseSpeed(input)
	local hum = c.humanoid
	if carriedSpeed > base + 0.5 then
		if heading.Magnitude < 0.5 then
			heading = unitOr(horizontal(c.root.AssemblyLinearVelocity), unitOr(input, Vector3.zero))
		end
		if input.Magnitude > 0.1 then
			local inputDir = input.Unit
			if heading.Magnitude > 0.5 and inputDir:Dot(heading) < -0.5 then
				carriedSpeed -= m.AirBrakeDecel * dt
			else
				heading = turnToward(heading, inputDir, m.AirTurnRate * dt)
			end
		end
		carriedSpeed = math.max(base, carriedSpeed - m.AirDecel * dt)
		-- Bumped into something: do not keep pushing at full speed.
		if now - momentumSetAt > bumpGrace(dt) and hSpeed < carriedSpeed * 0.5 then
			carriedSpeed = math.max(base, hSpeed)
		end
		hum.WalkSpeed = carriedSpeed
		if heading.Magnitude > 0.5 then
			hum:Move(heading, false)
		end
	else
		carriedSpeed = base
		heading = unitOr(horizontal(c.root.AssemblyLinearVelocity), heading)
		hum.WalkSpeed = base
	end
end

local function updateWallrun(
	c: CharCtx,
	now: number,
	dt: number,
	input: Vector3,
	hSpeed: number,
	grounded: boolean
)
	local cfg = Movement.Wallrun
	local root = c.root
	local reach = root.Size.X / 2 + cfg.DetectDistance + 0.5
	local hit = Workspace:Raycast(root.Position, -wallNormal * reach, excludeParams)
	local valid = hit ~= nil and isWallRunPart(hit.Instance) and math.abs(hit.Normal.Y) < 0.3
	if grounded then
		endWallrun(c, now)
		return
	end
	if
		not valid
		or now - wallStartedAt >= cfg.MaxDuration
		or input:Dot(wallNormal) > cfg.AwayInputDot
		or carriedSpeed < cfg.MinSpeed * 0.7
		or (now - wallStartedAt > math.max(0.2, 2.5 * dt) and hSpeed < cfg.MinSpeed * 0.5)
	then
		endWallrun(c, now)
		setState("Air")
		return
	end
	local h = hit :: RaycastResult
	wallPart = h.Instance :: BasePart
	wallNormal = unitOr(horizontal(h.Normal), wallNormal)
	local tangent = heading - wallNormal * heading:Dot(wallNormal)
	if tangent.Magnitude < 0.1 then
		endWallrun(c, now)
		setState("Air")
		return
	end
	heading = tangent.Unit
	carriedSpeed = math.max(carriedSpeed - Movement.Momentum.AirDecel * dt, 0)
	c.humanoid.WalkSpeed = carriedSpeed
	c.humanoid:Move(unitOr(heading - wallNormal * cfg.StickBias, heading), false)
	setState("WallRun")
end

local function updateSlide(
	c: CharCtx,
	now: number,
	dt: number,
	input: Vector3,
	hSpeed: number,
	grounded: boolean
)
	local cfg = Movement.Slide
	if not grounded then
		endSlide(c, now, false)
		return
	end
	if input.Magnitude > 0.1 then
		slideDir = turnToward(slideDir, input.Unit, cfg.SteerRate * dt)
	end
	slideSpeed = math.max(slideSpeed - cfg.Friction * dt, cfg.CrouchSpeed)
	if now - slideStartedAt > bumpGrace(dt) and hSpeed < slideSpeed * 0.5 then
		slideSpeed = math.max(hSpeed, cfg.CrouchSpeed)
	end
	if now - slideStartedAt >= cfg.Duration then
		endSlide(c, now, true)
		return
	end
	c.humanoid.WalkSpeed = slideSpeed
	c.humanoid:Move(slideDir, false)
	setState("Slide")
end

local function updateGround(c: CharCtx, now: number, dt: number, input: Vector3, hSpeed: number)
	local m = Movement.Momentum
	local base = baseSpeed(input)
	local hum = c.humanoid
	if crouching then
		hum.WalkSpeed = Movement.Slide.CrouchSpeed
		carriedSpeed = Movement.Slide.CrouchSpeed
		if input.Magnitude > 0.1 then
			heading = input.Unit
		end
		setState("Slide")
		return
	end
	if carriedSpeed > base + 0.5 then
		-- Carrying speed from a landing, slide or wall jump: keep going along the heading and bleed the
		-- extra off at GroundDecel. WASD turns the heading quickly, the opposite direction brakes, and no
		-- input keeps the heading (the default controls would otherwise stop the character dead).
		if heading.Magnitude < 0.5 then
			heading = unitOr(horizontal(c.root.AssemblyLinearVelocity), unitOr(input, Vector3.zero))
		end
		if input.Magnitude > 0.1 then
			local inputDir = input.Unit
			if heading.Magnitude > 0.5 and inputDir:Dot(heading) < -0.5 then
				carriedSpeed -= m.GroundBrakeDecel * dt
			else
				heading = turnToward(heading, inputDir, m.GroundTurnRate * dt)
			end
		end
		carriedSpeed = math.max(base, carriedSpeed - m.GroundDecel * dt)
		if now - momentumSetAt > bumpGrace(dt) and hSpeed < carriedSpeed * 0.5 then
			carriedSpeed = math.max(base, hSpeed)
		end
		hum.WalkSpeed = carriedSpeed
		if heading.Magnitude > 0.5 then
			hum:Move(heading, false)
		end
	else
		carriedSpeed = base
		if input.Magnitude > 0.1 then
			heading = input.Unit
		end
		hum.WalkSpeed = base
	end
	setState(if base == Movement.SprintSpeed then "Sprint" else "Ground")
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
-- since then, and input windows include this frame's dt.
local function onLanded(c: CharCtx, now: number, dt: number, vel: Vector3, hSpeed: number)
	wallrunsThisAir = 0
	endWallrun(c, now)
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
	else
		local entry = math.max(hSpeed, carriedSpeed)
		if
			queued
			and now - queued <= Movement.Slide.BufferTime + dt
			and Movement.Slide.Enabled
			and entry >= Movement.Slide.MinSpeedToSlide
		then
			startSlide(c, now, entry, unitOr(heading, unitOr(horizontal(vel), c.root.CFrame.LookVector)))
		end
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

	local grounded = false
	if MovementController.Grapple.Phase ~= "Attached" then
		local input = worldInput()
		local vel = c.root.AssemblyLinearVelocity
		local hSpeed = horizontal(vel).Magnitude
		grounded = isGrounded(c)
		if grounded then
			airJumpAvailable = true -- before onLanded: a buffered jump there spends it again
		end

		if grounded and not wasGrounded then
			onLanded(c, now, dt, vel, hSpeed)
		elseif not grounded and wasGrounded then
			momentumSetAt = now
			crouching = false
			leftGroundAt = now
		end
		wasGrounded = grounded

		if wallPart then
			updateWallrun(c, now, dt, input, hSpeed, grounded)
		elseif sliding then
			updateSlide(c, now, dt, input, hSpeed, grounded)
		elseif not grounded then
			if not tryStartWallrun(c, now, input) then
				updateAir(c, now, dt, input, hSpeed)
				setState("Air")
			end
		else
			updateGround(c, now, dt, input, hSpeed)
		end

		-- Stand up as soon as there is room; never jump into a low ceiling.
		if low and not sliding then
			if canStand(c) then
				setLow(c, false)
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
	updateVerticalAssist(c, now, grounded)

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
	if isGrounded(c) then
		return -- the Humanoid's own jump handles it
	end
	local now = os.clock()
	-- Coyote time: walked (or slid) off a ledge and pressed jump a moment later. Not after a jump, wall
	-- jump, wallrun or grapple (airJumpAvailable) and not while already rising.
	local sinceLeft = if wasGrounded then 0 else now - leftGroundAt
	if
		airJumpAvailable
		and not wallPart
		and not jumpBlocked
		and sinceLeft <= Movement.Jump.CoyoteTime
		and c.root.AssemblyLinearVelocity.Y < 1
	then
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
		endWallrun(c, now) -- drop off the wall
		setState("Air")
		return
	end
	if sliding then
		endSlide(c, now, isGrounded(c))
		return
	end
	if not isGrounded(c) then
		slideQueuedAt = now
		return
	end
	if now - lastSlideEndedAt < Movement.Slide.Cooldown then
		return
	end
	local hVel = horizontal(c.root.AssemblyLinearVelocity)
	local entry = hVel.Magnitude
	if entry < Movement.Slide.MinSpeedToSlide then
		return
	end
	startSlide(c, now, entry, unitOr(hVel, c.root.CFrame.LookVector))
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

local function teardown(reason: GrappleEndReason)
	local c = ctx
	if not c then
		return
	end
	local now = os.clock()
	endPull(c, now, reason) -- no-op unless attached; sends the one Release
	resetGrappleToIdle()
	endWallrun(c, now)
	sliding = false
	crouching = false
	setLow(c, false)
	setJumpBlocked(c, false)
	for _, conn in c.conns do
		conn:Disconnect()
	end
	table.clear(c.conns)
	c.pull:Destroy()
	c.align:Destroy()
	c.lift:Destroy()
	c.attachment:Destroy()
	ctx = nil

	carriedSpeed = 0
	heading = Vector3.zero
	wasGrounded = true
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
	endWallrun(c, now)
	if sliding then
		endSlide(c, now, true)
	end
	slideQueuedAt = nil
	jumpPressedAt = nil
	stopFloat()
	c.lift.Enabled = false
	carriedSpeed = Movement.WalkSpeed
	heading = Vector3.zero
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
		pull = pull,
		align = align,
		lift = lift,
		defaultHipHeight = humanoid.HipHeight,
		standClearance = Movement.Slide.StandClearance,
		lowParts = {},
	}
	ctx = c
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
				airJumpAvailable = false -- a real jump: no coyote jump on top of it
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
	}
end

function MovementController.Init(registry: { [string]: any })
	InputController = registry.InputController
end

function MovementController.Start()
	grappleNet = Net.Event("GrappleState")
	stateNet = Net.Event("MovementState")

	-- Find the PlayerModule controls in the background so input and the step bind right away. Until
	-- (or unless) they are found, getMoveVector falls back to Humanoid.MoveDirection.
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
		warn(
			`[Karton] MovementController: no PlayerModule controls ({lastError}); using Humanoid.MoveDirection`
		)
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
