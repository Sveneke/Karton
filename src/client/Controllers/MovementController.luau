--!strict
--[[
	MovementController (owner: karton-movement)

	First-person PC traversal on the local, client-owned character: sprint, slide (with standing
	clearance), jump, wallrun, wall jump and the shoulder grapple. Tuning: Shared.Config.Movement (TEMP).

	One mover at a time:
	  - Ground, sprint, slide, air and wallrun: the Humanoid is the only horizontal mover. We set
	    WalkSpeed to the carried speed and, while carrying momentum, override Humanoid:Move after the
	    default ControlModule each frame. Wallrun adds one upward VectorForce (partial anti-gravity).
	  - Grapple pull: Humanoid goes to the Physics state (its controller is off) and one LinearVelocity
	    with an acceleration-limited MaxForce pulls the root; an AlignOrientation keeps it upright, facing
	    the camera yaw. The camera is never locked.
	  Speed changes are rates times dt (or physics constraints), never per-frame factors.

	Input: InputController actions only (Sprint, Slide, Jump, Grapple), bound once in Start. WASD is read
	from the default PlayerModule ControlModule. Per-character state resets on CharacterAdded / Died.

	Network: GrappleState("Attach", anchor, point) on attach, GrappleState("Release") exactly once when an
	attached pull ends for any reason. MovementState(state) on change, at most 1 per StateSendInterval.

	While crouched under something low after a slide, State stays "Slide" (Types.MoveState has no Crouch).
	GetSpeed() returns horizontal speed in studs/s.
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Movement = require(Shared.Config.Movement)
local Net = require(Shared.Net)
local Signal = require(Shared.Util.Signal)
local Types = require(Shared.Types)
local TagsModule = require(Shared.Tags)

local Tags = TagsModule.Tags
local Attributes = TagsModule.Attributes

type MoveState = Types.MoveState
type GrapplePhase = Types.GrapplePhase
type GrappleEndReason = Types.GrappleEndReason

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
}

type CharCtx = {
	character: Model,
	humanoid: Humanoid,
	root: BasePart,
	conns: { RBXScriptConnection },
	attachment: Attachment,
	pull: LinearVelocity,
	align: AlignOrientation,
	lift: VectorForce,
	defaultHipHeight: number,
	lowParts: { [BasePart]: string },
}

local player = Players.LocalPlayer
local InputController: any = nil
local controls: any = nil -- PlayerModule ControlModule (WASD move vector)
local grappleNet: RemoteEvent? = nil
local stateNet: RemoteEvent? = nil

local ctx: CharCtx? = nil

-- Held actions
local sprintHeld = false
local grappleHeld = false

-- Momentum
local carriedSpeed = 0
local heading = Vector3.zero -- horizontal unit vector (or zero)
local momentumSetAt = 0
local wasGrounded = true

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

local function getMoveVector(): Vector3
	if controls then
		local ok, v = pcall(function()
			return controls:GetMoveVector()
		end)
		if ok and typeof(v) == "Vector3" then
			return v
		end
	end
	return Vector3.zero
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

local function baseSpeed(input: Vector3): number
	if sprintHeld and input.Magnitude > 0.1 then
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

------------------------------------------------------------------------------------------------------
-- Low stance and standing clearance

local function canStand(c: CharCtx): boolean
	local root = c.root
	local feetY = root.Position.Y - root.Size.Y / 2 - c.humanoid.HipHeight
	local startHeight = 0.5
	local rotation = root.CFrame - root.CFrame.Position
	local origin = CFrame.new(root.Position.X, feetY + startHeight, root.Position.Z) * rotation
	local size = Vector3.new(root.Size.X * 0.9, 0.2, math.max(root.Size.Z, 1) * 0.9)
	local distance = Movement.Slide.StandClearance - startHeight - 0.1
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
			part.CollisionGroup = group
		end
		table.clear(c.lowParts)
		setJumpBlocked(c, false)
	end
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
	local entrySpeed = math.max(horizontal(vel).Magnitude, Movement.Wallrun.MinSpeed)
	carriedSpeed = math.min(entrySpeed, Movement.Momentum.MaxCarriedSpeed)
	heading = tangent
	momentumSetAt = now
	local vy = math.clamp(vel.Y, Movement.Wallrun.EntryMinRise, Movement.Wallrun.EntryMaxRise)
	c.root.AssemblyLinearVelocity = Vector3.new(vel.X, vy, vel.Z)
	c.lift.Force =
		Vector3.new(0, c.root.AssemblyMass * Workspace.Gravity * (1 - Movement.Wallrun.GravityScale), 0)
	c.lift.Enabled = true
	setState("WallRun")
end

local function endWallrun(c: CharCtx, now: number)
	if not wallPart then
		return
	end
	c.lift.Enabled = false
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
	local h = heading * carriedSpeed + normal * cfg.WallJumpAwaySpeed
	c.root.AssemblyLinearVelocity = Vector3.new(h.X, cfg.WallJumpUpSpeed, h.Z)
	carriedSpeed = math.min(h.Magnitude, Movement.Momentum.MaxCarriedSpeed)
	heading = unitOr(h, heading)
	momentumSetAt = now
	setState("Air")
end

local function tryWallJump()
	local c = ctx
	if not c or MovementController.Grapple.Phase == "Attached" then
		return
	end
	local now = os.clock()
	if wallPart then
		wallJump(c, now, wallNormal)
	elseif
		lastWallPart
		and now - lastWallLeftAt <= Movement.Wallrun.WallJumpCoyoteTime
		and not isGrounded(c)
	then
		wallJump(c, now, lastWallNormal)
	end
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

-- Ends an attached pull for any reason. Sends exactly one "Release" per "Attach".
local function endPull(c: CharCtx, now: number, reason: GrappleEndReason)
	if MovementController.Grapple.Phase ~= "Attached" then
		return
	end
	c.pull.Enabled = false
	c.align.Enabled = false
	local hum = c.humanoid
	if hum.Health > 0 and hum:GetState() == Enum.HumanoidStateType.Physics then
		hum:ChangeState(Enum.HumanoidStateType.Freefall)
	end
	local hVel = horizontal(c.root.AssemblyLinearVelocity)
	carriedSpeed = math.min(hVel.Magnitude, Movement.Momentum.MaxCarriedSpeed)
	heading = unitOr(hVel, heading)
	momentumSetAt = now
	wasGrounded = false
	MovementController.Grapple.ReleasedAt = now
	MovementController.Grapple.CooldownEndsAt = now + Movement.Grapple.Cooldown
	if attachReported then
		attachReported = false
		if grappleNet then
			grappleNet:FireServer("Release")
		end
	end
	local _ = reason -- why the pull ended; for the Build 02 debug overlay
	beginRetract(now)
end

local function attach(c: CharCtx, now: number, anchor: BasePart)
	-- One mover: stop slide / wallrun before the pull takes over.
	if sliding then
		endSlide(c, now, false)
	end
	crouching = false
	endWallrun(c, now)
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

local function updatePull(c: CharCtx, now: number)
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

	local speed = cfg.PullSpeed
	if dist < cfg.ArriveDistance then
		speed *= math.max(dist / cfg.ArriveDistance, 0.15)
	end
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

local function updateGrapple(c: CharCtx, now: number)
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
		updatePull(c, now)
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
		if now - momentumSetAt > 0.15 and hSpeed < carriedSpeed * 0.5 then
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
		or (now - wallStartedAt > 0.2 and hSpeed < cfg.MinSpeed * 0.5)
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
	if now - slideStartedAt > 0.15 and hSpeed < slideSpeed * 0.5 then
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

local function updateGround(c: CharCtx, dt: number, input: Vector3)
	local base = baseSpeed(input)
	if input.Magnitude < 0.1 then
		carriedSpeed = base
	elseif carriedSpeed > base then
		carriedSpeed = math.max(base, carriedSpeed - Movement.Momentum.GroundDecel * dt)
	else
		carriedSpeed = base
	end
	if input.Magnitude > 0.1 then
		heading = input.Unit
	end
	if crouching then
		c.humanoid.WalkSpeed = Movement.Slide.CrouchSpeed
		carriedSpeed = Movement.Slide.CrouchSpeed
		setState("Slide")
		return
	end
	c.humanoid.WalkSpeed = carriedSpeed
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

local function step(rawDt: number)
	frameId += 1
	local now = os.clock()
	local c = ctx
	if not c then
		sendStateIfDue(now)
		return
	end
	local dt = math.min(rawDt, 0.1)
	refreshParams(false)

	updateGrapple(c, now)

	if MovementController.Grapple.Phase ~= "Attached" then
		local input = worldInput()
		local vel = c.root.AssemblyLinearVelocity
		local hSpeed = horizontal(vel).Magnitude
		local grounded = isGrounded(c)

		if grounded and not wasGrounded then
			-- Landed
			wallrunsThisAir = 0
			endWallrun(c, now)
			lastWallPart = nil
			local queued = slideQueuedAt
			slideQueuedAt = nil
			local entry = math.max(hSpeed, carriedSpeed)
			if
				queued
				and now - queued <= Movement.Slide.BufferTime
				and Movement.Slide.Enabled
				and entry >= Movement.Slide.MinSpeedToSlide
			then
				startSlide(c, now, entry, unitOr(heading, unitOr(horizontal(vel), c.root.CFrame.LookVector)))
			end
		elseif not grounded and wasGrounded then
			momentumSetAt = now
			crouching = false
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
			updateGround(c, dt, input)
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

	sendStateIfDue(now)
end

------------------------------------------------------------------------------------------------------
-- Input handlers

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
	carriedSpeed = Movement.WalkSpeed
	heading = Vector3.zero
	c.root.AssemblyLinearVelocity = Vector3.zero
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
	if player.Character ~= character or humanoid.Health <= 0 then
		return -- replaced or died while waiting
	end

	humanoid.UseJumpPower = true
	humanoid.JumpPower = Movement.JumpPower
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
	lift.Name = "KartonWallrunLift"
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
		lowParts = {},
	}
	ctx = c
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

function MovementController.Init(registry: { [string]: any })
	InputController = registry.InputController
end

function MovementController.Start()
	grappleNet = Net.Event("GrappleState")
	stateNet = Net.Event("MovementState")

	local playerScripts = player:WaitForChild("PlayerScripts", 10)
	local playerModule = playerScripts and playerScripts:WaitForChild("PlayerModule", 10)
	if playerModule and playerModule:IsA("ModuleScript") then
		local requireAny: any = require -- PlayerModule is a Roblox-provided module (not statically typed)
		local ok, result = pcall(function()
			return requireAny(playerModule):GetControls()
		end)
		if ok then
			controls = result
		end
	end
	if not controls then
		warn("[Karton] MovementController: no PlayerModule controls; momentum steering disabled")
	end

	if InputController then
		InputController.ActionBegan:Connect(function(action: string)
			if action == "Sprint" then
				sprintHeld = true
			elseif action == "Slide" then
				onSlidePressed()
			elseif action == "Jump" then
				tryWallJump()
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

	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Input.Value + 1, step)

	player.CharacterAdded:Connect(setupCharacter)
	if player.Character then
		task.spawn(setupCharacter, player.Character)
	end
end

return MovementController
