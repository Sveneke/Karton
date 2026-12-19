--!strict
--[[
	CharacterPoseController (owner: karton-characters)

	Procedural third-person poses for EVERY character in the game (other players and the local one;
	first person hides the local body, but its pose is kept correct for shadows, mirrors and
	spectating). No animation assets: the default Animate script keeps playing idle / walk / run /
	fall, and this layer writes Motor6D.Transform on top of it in RunService.PreSimulation (after the
	animators have written their Transforms for the frame).

	Pose layers, blended with frame-rate independent time constants (alpha = 1 - exp(-dt / tau)):
	  locomotion  default Animate run / walk, untouched (legs) while grounded
	  Sprint      forward lean
	  Slide       lean back, lead leg straight forward, trailing leg tucked; feet follow the floor
	              (one downward ray) because the slide lowers the root
	  Air         knees tucked, slight forward lean (also partly while grappling)
	  WallRun     body rolls away from the wall (wall side found with a short ray against WallRun
	              parts), left arm out for balance
	  Grapple     left arm reaches toward GrapplePoint (the shoulder claw does the pulling)
	  Landing     short dip with knees bending, when MoveState goes Air / WallRun / Grapple -> ground
	Upper body, layered over every movement pose:
	  Aim         the rifle ("KartonRifle3P", Motor6D "KartonRifleMotor" from EquipmentService) sits
	              shouldered on the UpperTorso; both arms reach it with two-bone IK (right hand on the
	              grip, left hand on the Support attachment). The rifle stays level while the body
	              leans and pitches toward the aim (local: camera pitch; others: the direction of their
	              last replicated shot, held briefly).
	  Recoil      kick back + muzzle rise per shot (local: WeaponController.Fired; others: ShotReplicate)
	  Reload      rifle rolls and drops, left hand works the magazine (local: WeaponController.Reloading;
	              others: only if the lead adds a replicated reload attribute, see Tags proposal)

	HIT FAIRNESS: the server raycasts against unposed server parts. After building the torso offsets
	(Root, Waist, Neck) this controller runs forward kinematics with and without its own layer and
	scales the layer down until the Head stays within Tuning.HeadLimit (0.5 studs) and the UpperTorso
	within Tuning.TorsoLimit (0.75 studs) of their unposed (Animate-only) positions. Arms, legs and
	cosmetic equipment are free. Every cosmetic part stays CanQuery = false.

	Base detection: a joint that no animation track drives keeps whatever we wrote last frame, so the
	written value is remembered and, when it is still in place, the stored base is reused instead of
	stacking offsets frame after frame.

	Lifecycle: per-character state keyed by the character Model, created on CharacterAdded, dropped on
	Died (Transforms restored once), CharacterRemoving, removal from the DataModel or PlayerRemoving.
	All global connections are made once in Start.
	R15 only. R6 or incomplete rigs are left to the default Animate script.
	Every number in Tuning is TEMP.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Movement = require(Shared.Config.Movement)
local Net = require(Shared.Net)
local RifleModel = require(Shared.Equipment.RifleModel)
local TagsModule = require(Shared.Tags)
local WeaponTuning = require(Shared.Config.WeaponTuning)

local Attributes = TagsModule.Attributes
local Tags = TagsModule.Tags

local RIFLE_NAME = "KartonRifle3P"
local RIFLE_MOTOR_NAME = "KartonRifleMotor"
local GRIP_TILT = CFrame.Angles(math.rad(-15), 0, 0) -- matches RifleModel's swept-back pistol grip

local CharacterPoseController = {
	Priority = 75,
	-- EVERY VALUE IS TEMP (Build 02).
	Tuning = {
		-- Hit fairness (contract, docs/BUILD02_INTERFACES.md). Margin keeps us safely inside.
		HeadLimit = 0.5,
		TorsoLimit = 0.75,
		LimitMargin = 0.92,

		-- Blend time constants (seconds to ~63% of the way)
		PoseTau = 0.09, -- movement poses
		ArmTau = 0.07, -- arms onto / off the rifle
		AimTau = 0.07, -- aim pitch follow
		ReloadTau = 0.1,
		LandRiseTau = 0.03, -- dip goes down this fast
		LandDecayTau = 0.11, -- and comes back up this fast
		KickDecayTau = 0.07,

		-- Movement poses (degrees / studs / fraction of leg length)
		SprintLeanDeg = 9,
		SprintWaistDeg = 4,
		SlideLeanBackDeg = 14,
		SlideWaistBackDeg = 8,
		SlideLeadReach = 0.97, -- lead leg straightness
		SlideTuckReach = 0.5, -- trailing leg forward reach relative to the lead leg
		AirLeanDeg = 6,
		AirTuck = 0.42, -- feet lift (fraction of leg length)
		AirTuckGrapple = 0.6, -- fraction of the Air pose while hanging on the grapple
		WallLeanDeg = 13,
		WallWaistDeg = 6,
		WallArmUp = 0.35, -- left arm lift when the wall is on the right
		GrappleReach = 0.92, -- left arm extension toward the anchor
		LandDip = 0.38, -- studs of root dip at full landing impulse

		-- Upper body
		AimPitchMaxDeg = 55,
		AimWaistShare = 0.3, -- share of the aim pitch done by the waist (rest by the rifle and arms)
		RemoteAimHold = 0.7, -- seconds a replicated shot direction keeps steering another player's aim
		RecoilBack = 0.14, -- studs
		RecoilPitchDeg = 8,
		RecoilWaistDeg = 1.5,
		ReloadRollDeg = 38,
		ReloadPitchDeg = -24,
		ReloadDrop = 0.22,
		ReloadCycle = 0.75, -- seconds per magazine tug
		ReloadPull = 0.3, -- studs the left hand pulls the magazine down

		-- Studio check: warn if the standing height is above this (Slide clearance, 3.0-stud low beam)
		MaxStandingHeight = 5.6,
	},
}

local T = CharacterPoseController.Tuning
local rad = math.rad

local JOINT_SPECS: { { string } } = {
	{ "root", "LowerTorso", "Root" },
	{ "waist", "UpperTorso", "Waist" },
	{ "neck", "Head", "Neck" },
	{ "rShoulder", "RightUpperArm", "RightShoulder" },
	{ "rElbow", "RightLowerArm", "RightElbow" },
	{ "rWrist", "RightHand", "RightWrist" },
	{ "lShoulder", "LeftUpperArm", "LeftShoulder" },
	{ "lElbow", "LeftLowerArm", "LeftElbow" },
	{ "lWrist", "LeftHand", "LeftWrist" },
	{ "rHip", "RightUpperLeg", "RightHip" },
	{ "rKnee", "RightLowerLeg", "RightKnee" },
	{ "rAnkle", "RightFoot", "RightAnkle" },
	{ "lHip", "LeftUpperLeg", "LeftHip" },
	{ "lKnee", "LeftLowerLeg", "LeftKnee" },
	{ "lAnkle", "LeftFoot", "LeftAnkle" },
}

type Joints = { [string]: Motor6D }

type RifleRig = {
	motor: Motor6D,
	scale: number,
	support: Vector3, -- left hand hold, rifle frame
	magWell: Vector3, -- magazine, rifle frame
}

type CharState = {
	player: Player,
	character: Model,
	isLocal: boolean,
	joints: Joints?,
	rifle: RifleRig?,
	base: { [Motor6D]: CFrame },
	written: { [Motor6D]: CFrame },
	-- blended weights 0..1
	sprint: number,
	slide: number,
	air: number,
	wall: number,
	grapple: number,
	reload: number,
	arms: number,
	land: number,
	landImpulse: number,
	kick: number,
	aimPitch: number, -- radians, smoothed
	slideDrop: number, -- studs the floor is above the rest floor (slide lowers the root)
	wallSide: number, -- +1 wall on the right, -1 on the left
	lastState: string,
	grapplePoint: Vector3?,
	aimDir: Vector3?,
	aimUntil: number,
	reloadClock: number,
	defaultHip: number,
	dead: boolean,
	heightReported: boolean,
	spawnedAt: number,
	conns: { RBXScriptConnection },
}

local localPlayer = Players.LocalPlayer
local MovementController: any = nil
local WeaponController: any = nil
local states: { [Model]: CharState } = {}
local started = false

local wallParams = RaycastParams.new()
wallParams.FilterType = Enum.RaycastFilterType.Include
local floorParams = RaycastParams.new()
floorParams.FilterType = Enum.RaycastFilterType.Exclude

--------------------------------------------------------------------------------------------------
-- Math helpers

local function approach(current: number, target: number, dt: number, tau: number): number
	return current + (target - current) * (1 - math.exp(-dt / math.max(tau, 1e-3)))
end

local function decay(value: number, dt: number, tau: number): number
	return value * math.exp(-dt / math.max(tau, 1e-3))
end

local function anyPerpendicular(v: Vector3): Vector3
	local c = v:Cross(Vector3.xAxis)
	if c.Magnitude < 1e-3 then
		c = v:Cross(Vector3.zAxis)
	end
	return c.Unit
end

-- Smallest rotation turning direction a into direction b.
local function rotBetween(a: Vector3, b: Vector3): CFrame
	if a.Magnitude < 1e-6 or b.Magnitude < 1e-6 then
		return CFrame.identity
	end
	local ua, ub = a.Unit, b.Unit
	local d = math.clamp(ua:Dot(ub), -1, 1)
	if d > 0.999999 then
		return CFrame.identity
	end
	local axis = ua:Cross(ub)
	if axis.Magnitude < 1e-6 then
		axis = anyPerpendicular(ua)
	end
	return CFrame.fromAxisAngle(axis.Unit, math.acos(d))
end

--[[
	Two-bone IK for a Motor6D chain m1 (shoulder / hip) -> m2 (elbow / knee) -> m3 (wrist / ankle).
	J: m1's joint frame (Part0 * C0) in a common space S. target: where m3's joint should go (S).
	pole: which way the middle joint bends (S). hand: optional wanted CFrame of m3.Part1 (S).
	Returns Transforms for m1, m2 and (if hand) m3.
]]
local function solveTwoBone(
	J: CFrame,
	m1: Motor6D,
	m2: Motor6D,
	m3: Motor6D,
	target: Vector3,
	pole: Vector3,
	hand: CFrame?
): (CFrame, CFrame, CFrame?)
	local a = m1.C1:PointToObjectSpace(m2.C0.Position)
	local M = m1.C1:Inverse() * m2.C0
	local b = m2.C1:PointToObjectSpace(m3.C0.Position)
	local L1, L2 = a.Magnitude, b.Magnitude
	if L1 < 1e-3 or L2 < 1e-3 then
		return CFrame.identity, CFrame.identity, nil
	end
	local t = J:PointToObjectSpace(target)
	local tHat = if t.Magnitude > 1e-4 then t.Unit else a.Unit
	local dist = math.clamp(t.Magnitude, math.abs(L1 - L2) + 1e-3, (L1 + L2) * 0.999)
	local cosA = math.clamp((L1 * L1 + dist * dist - L2 * L2) / (2 * L1 * dist), -1, 1)
	local sinA = math.sqrt(math.max(0, 1 - cosA * cosA))
	local p = J:VectorToObjectSpace(pole)
	local perp = p - tHat * p:Dot(tHat)
	perp = if perp.Magnitude > 1e-4 then perp.Unit else anyPerpendicular(tHat)
	local elbow = tHat * (L1 * cosA) + perp * (L1 * sinA)
	local T1 = rotBetween(a, elbow)
	local K = T1 * M
	local T2 = rotBetween(b, K:PointToObjectSpace(tHat * dist))
	if not hand then
		return T1, T2, nil
	end
	local wristFrame = J * K * T2 * (m2.C1:Inverse() * m3.C0)
	return T1, T2, (wristFrame:Inverse() * hand * m3.C1).Rotation
end

-- Where m3's joint must be for m3.Part1 to sit at `hand`.
local function jointForHand(m3: Motor6D, hand: CFrame): Vector3
	return hand * m3.C1.Position
end

--------------------------------------------------------------------------------------------------
-- Rig lookup

local function resolveJoints(character: Model): Joints?
	local joints: Joints = {}
	for _, spec in JOINT_SPECS do
		local part = character:FindFirstChild(spec[2])
		local motor = if part then part:FindFirstChild(spec[3]) else nil
		if not motor or not motor:IsA("Motor6D") or motor.Part0 == nil or motor.Part1 == nil then
			return nil
		end
		joints[spec[1]] = motor :: Motor6D
	end
	return joints
end

local function jointsValid(joints: Joints): boolean
	for _, m in joints do
		if m.Parent == nil or m.Part0 == nil or m.Part1 == nil then
			return false
		end
	end
	return true
end

local function resolveRifle(st: CharState): RifleRig?
	local current = st.rifle
	if current and current.motor.Parent ~= nil and current.motor:IsDescendantOf(st.character) then
		return current
	end
	st.rifle = nil
	local model = st.character:FindFirstChild(RIFLE_NAME)
	if not model or not model:IsA("Model") then
		return nil
	end
	local grip = (model :: Model).PrimaryPart
	if not grip then
		return nil
	end
	local motor = grip:FindFirstChild(RIFLE_MOTOR_NAME)
	local gripAtt = grip:FindFirstChild(WeaponTuning.GripAttachmentName)
	local support = grip:FindFirstChild(RifleModel.SupportAttachmentName)
	local mag = grip:FindFirstChild(RifleModel.MagWellAttachmentName)
	if
		not (motor and motor:IsA("Motor6D"))
		or not (gripAtt and gripAtt:IsA("Attachment"))
		or not (support and support:IsA("Attachment"))
		or not (mag and mag:IsA("Attachment"))
	then
		return nil
	end
	local toRifle = (gripAtt :: Attachment).CFrame:Inverse()
	local scaleAttr = model:GetAttribute("KartonScale")
	local rig: RifleRig = {
		motor = motor :: Motor6D,
		scale = if type(scaleAttr) == "number" then scaleAttr else 1,
		support = (toRifle * (support :: Attachment).CFrame).Position,
		magWell = (toRifle * (mag :: Attachment).CFrame).Position,
	}
	st.rifle = rig
	return rig
end

--------------------------------------------------------------------------------------------------
-- Transform bookkeeping

local function readBase(st: CharState, m: Motor6D): CFrame
	local cur = m.Transform
	local w = st.written[m]
	if w ~= nil and cur == w then
		return st.base[m] or CFrame.identity
	end
	st.base[m] = cur
	return cur
end

local function write(st: CharState, m: Motor6D, cf: CFrame)
	m.Transform = cf
	st.written[m] = m.Transform -- read back so the equality test sees the stored precision
end

local function restore(st: CharState)
	for m, cf in st.base do
		if m.Parent ~= nil and st.written[m] ~= nil and m.Transform == st.written[m] then
			m.Transform = cf
		end
	end
	local rifle = st.rifle
	if rifle and rifle.motor.Parent ~= nil then
		rifle.motor.Transform = CFrame.identity
	end
	table.clear(st.base)
	table.clear(st.written)
end

--------------------------------------------------------------------------------------------------
-- Inputs

local function readMoveState(st: CharState): string
	if st.isLocal and MovementController and type(MovementController.State) == "string" then
		return MovementController.State
	end
	local s = st.character:GetAttribute(Attributes.MoveState)
	return if type(s) == "string" then s else "Ground"
end

local function readGrapple(st: CharState): (string, Vector3?)
	if st.isLocal and MovementController and type(MovementController.Grapple) == "table" then
		local g = MovementController.Grapple
		return if type(g.Phase) == "string" then g.Phase else "Idle",
			if typeof(g.Point) == "Vector3" then g.Point else nil
	end
	local phase = st.character:GetAttribute(Attributes.GrapplePhase)
	local point = st.character:GetAttribute(Attributes.GrapplePoint)
	return if type(phase) == "string" then phase else "Idle",
		if typeof(point) == "Vector3" then point else nil
end

local function readReloading(st: CharState): boolean
	if st.isLocal then
		return WeaponController ~= nil and WeaponController.Reloading == true
	end
	-- Other players: WeaponService replicates Attributes.Reloading on the character.
	local attrName = (Attributes :: any).Reloading
	return type(attrName) == "string" and st.character:GetAttribute(attrName) == true
end

local function isGrounded(state: string): boolean
	return state == "Ground" or state == "Sprint" or state == "Slide"
end

-- +1 when the closest WallRun surface is on the character's right, -1 on the left, 0 if none.
local function findWallSide(root: BasePart): number
	wallParams.FilterDescendantsInstances = CollectionService:GetTagged(Tags.WallRun)
	local reach = Movement.Wallrun.DetectDistance + root.Size.X / 2 + 1
	local right = root.CFrame.RightVector * reach
	local hitR = Workspace:Raycast(root.Position, right, wallParams)
	local hitL = Workspace:Raycast(root.Position, -right, wallParams)
	if hitR and (not hitL or hitR.Distance <= hitL.Distance) then
		return 1
	elseif hitL then
		return -1
	end
	return 0
end

--------------------------------------------------------------------------------------------------
-- Per-frame pose

type TorsoOffsets = { root: CFrame, waist: CFrame, neck: CFrame }

local function torsoFK(j: Joints, rootT: CFrame, waistT: CFrame, neckT: CFrame): (CFrame, CFrame, CFrame)
	local lower = j.root.C0 * rootT * j.root.C1:Inverse()
	local upper = lower * j.waist.C0 * waistT * j.waist.C1:Inverse()
	local head = upper * j.neck.C0 * neckT * j.neck.C1:Inverse()
	return lower, upper, head
end

local function legRestAnkle(lowerRest: CFrame, hip: Motor6D, knee: Motor6D, ankle: Motor6D): Vector3
	local upperLeg = lowerRest * hip.C0 * hip.C1:Inverse()
	local lowerLeg = upperLeg * knee.C0 * knee.C1:Inverse()
	return (lowerLeg * ankle.C0).Position
end

local function legLength(hip: Motor6D, knee: Motor6D, ankle: Motor6D): number
	return hip.C1:PointToObjectSpace(knee.C0.Position).Magnitude
		+ knee.C1:PointToObjectSpace(ankle.C0.Position).Magnitude
end

local function reportHeight(st: CharState, j: Joints, root: BasePart, humanoid: Humanoid)
	st.heightReported = true
	local head = j.neck.Part1 :: BasePart
	local foot = j.rAnkle.Part1 :: BasePart
	local _, _, headRest = torsoFK(j, CFrame.identity, CFrame.identity, CFrame.identity)
	local lowerRest = j.root.C0 * j.root.C1:Inverse()
	local upperLeg = lowerRest * j.rHip.C0 * j.rHip.C1:Inverse()
	local footRest = upperLeg * j.rKnee.C0 * j.rKnee.C1:Inverse() * j.rAnkle.C0 * j.rAnkle.C1:Inverse()
	local headTop = headRest.Y + head.Size.Y / 2
	local floor = -(root.Size.Y / 2 + humanoid.HipHeight)
	local footBottom = footRest.Y - foot.Size.Y / 2
	local height = headTop - math.min(floor, footBottom)
	local msg = string.format(
		"[Karton] CharacterPose: standing height %.2f studs (limit %.1f), HipHeight %.2f",
		height,
		T.MaxStandingHeight,
		humanoid.HipHeight
	)
	if height > T.MaxStandingHeight then
		warn(msg .. " -> lower CharacterLook.Scales.Height")
	else
		print(msg)
	end
end

local function updateCharacter(st: CharState, dt: number, now: number)
	if st.dead then
		return
	end
	local character = st.character
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local rootInst = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or not rootInst or not rootInst:IsA("BasePart") then
		return
	end
	local root = rootInst :: BasePart
	if humanoid.Health <= 0 then
		st.dead = true
		restore(st)
		return
	end
	local j = st.joints
	if not j or not jointsValid(j) then
		j = resolveJoints(character)
		st.joints = j
		table.clear(st.base)
		table.clear(st.written)
	end
	if not j then
		return
	end
	if humanoid.HipHeight > st.defaultHip then
		st.defaultHip = humanoid.HipHeight
	end
	if st.isLocal and not st.heightReported and now - st.spawnedAt > 1 and RunService:IsStudio() then
		reportHeight(st, j, root, humanoid)
	end
	local rifle = resolveRifle(st)

	-- 1. Inputs -> target weights
	local state = readMoveState(st)
	local phase, point = readGrapple(st)
	local grappling = (phase == "Attached" or phase == "Deploying") and point ~= nil
	if point then
		st.grapplePoint = point
	end
	if isGrounded(state) and not isGrounded(st.lastState) then
		st.landImpulse = 1
	end
	st.lastState = state

	local wallTarget = 0
	if state == "WallRun" then
		local side = findWallSide(root)
		if side ~= 0 then
			st.wallSide = side
		end
		wallTarget = 1
	end
	local airTarget = if state == "Air" then 1 elseif state == "Grapple" then T.AirTuckGrapple else 0
	local reloading = readReloading(st)
	if reloading then
		st.reloadClock += dt
	else
		st.reloadClock = 0
	end

	st.sprint = approach(st.sprint, if state == "Sprint" then 1 else 0, dt, T.PoseTau)
	st.slide = approach(st.slide, if state == "Slide" then 1 else 0, dt, T.PoseTau)
	st.air = approach(st.air, airTarget, dt, T.PoseTau)
	st.wall = approach(st.wall, wallTarget, dt, T.PoseTau)
	st.grapple = approach(st.grapple, if grappling then 1 else 0, dt, T.PoseTau)
	st.reload = approach(st.reload, if reloading then 1 else 0, dt, T.ReloadTau)
	st.arms = approach(st.arms, if rifle then 1 else 0, dt, T.ArmTau)
	st.landImpulse = decay(st.landImpulse, dt, T.LandDecayTau)
	st.land = approach(st.land, st.landImpulse, dt, T.LandRiseTau)
	st.kick = decay(st.kick, dt, T.KickDecayTau)

	-- Aim pitch: local camera, or the last replicated shot of another player.
	local pitchTarget = 0
	if st.isLocal then
		local cam = Workspace.CurrentCamera
		if cam then
			pitchTarget = math.asin(math.clamp(cam.CFrame.LookVector.Y, -1, 1))
		end
	elseif st.aimDir and now < st.aimUntil then
		pitchTarget = math.asin(math.clamp((st.aimDir :: Vector3).Y, -1, 1))
	end
	local maxPitch = rad(T.AimPitchMaxDeg)
	st.aimPitch = approach(st.aimPitch, math.clamp(pitchTarget, -maxPitch, maxPitch), dt, T.AimTau)

	-- Floor under a sliding character (the slide lowers the root, legs must go forward, not into it).
	if st.slide > 0.01 then
		local restFloor = root.Size.Y / 2 + st.defaultHip
		floorParams.FilterDescendantsInstances = { character }
		local hit = Workspace:Raycast(root.Position, Vector3.new(0, -(restFloor + 1.5), 0), floorParams)
		local drop = if hit then restFloor - hit.Distance else st.defaultHip - Movement.Slide.LowHipHeight
		st.slideDrop = approach(st.slideDrop, math.clamp(drop, 0, st.defaultHip), dt, 0.04)
	else
		st.slideDrop = 0
	end

	-- 2. Torso offsets (radians; +pitch = lean back, +roll = head to the character's left)
	local wallRoll = st.wallSide * rad(T.WallLeanDeg) * st.wall
	local rootPitch = -rad(T.SprintLeanDeg) * st.sprint
		+ rad(T.SlideLeanBackDeg) * st.slide
		- rad(T.AirLeanDeg) * st.air * (1 - st.slide)
	local waistPitch = -rad(T.SprintWaistDeg) * st.sprint
		+ rad(T.SlideWaistBackDeg) * st.slide
		+ st.aimPitch * T.AimWaistShare
		+ rad(T.RecoilWaistDeg) * st.kick
	local waistRoll = st.wallSide * rad(T.WallWaistDeg) * st.wall
	local dip = T.LandDip * st.land

	local baseRoot = readBase(st, j.root)
	local baseWaist = readBase(st, j.waist)
	local baseNeck = readBase(st, j.neck)
	local _, baseUpper, baseHead = torsoFK(j, baseRoot, baseWaist, baseNeck)

	local function offsets(k: number): TorsoOffsets
		local rp, wp = rootPitch * k, waistPitch * k
		local rr, wr = wallRoll * k, waistRoll * k
		return {
			root = CFrame.new(0, -dip * k, 0) * CFrame.Angles(rp, 0, rr),
			waist = CFrame.Angles(wp, 0, wr),
			-- keep the head level and looking along the aim
			neck = CFrame.Angles(-(rp + wp) * 0.8 + st.aimPitch * 0.4 * k, 0, -(rr + wr) * 0.6),
		}
	end

	-- Hit fairness: scale the torso layer until Head and UpperTorso stay inside the limits.
	local headLimit = T.HeadLimit * T.LimitMargin
	local torsoLimit = T.TorsoLimit * T.LimitMargin
	local k = 1
	local off = offsets(k)
	local lower, upper = CFrame.identity, CFrame.identity
	local fits = false
	for _ = 1, 5 do
		local l, u, h = torsoFK(j, off.root * baseRoot, off.waist * baseWaist, off.neck * baseNeck)
		lower, upper = l, u
		local ratio = math.max(
			(h.Position - baseHead.Position).Magnitude / headLimit,
			(u.Position - baseUpper.Position).Magnitude / torsoLimit
		)
		if ratio <= 1 then
			fits = true
			break
		end
		k *= 0.97 / ratio
		off = offsets(k)
	end
	if not fits then
		k = 0
		off = offsets(0)
		lower, upper = torsoFK(j, baseRoot, baseWaist, baseNeck)
	end
	local torsoPitch = (rootPitch + waistPitch - st.aimPitch * T.AimWaistShare) * k

	-- 3. Rifle (UpperTorso space): level against the body lean, pitched to the aim, recoil, reload.
	local rifleT = CFrame.identity
	local rifleFrame: CFrame? = nil
	if rifle then
		local r = st.reload
		local pitch = -torsoPitch
			+ st.aimPitch * (1 - T.AimWaistShare)
			+ rad(T.RecoilPitchDeg) * st.kick
			+ rad(T.ReloadPitchDeg) * r
		rifleT = CFrame.new(0, -T.ReloadDrop * r, T.RecoilBack * st.kick)
			* CFrame.Angles(pitch, 0, rad(T.ReloadRollDeg) * r)
		rifleFrame = rifle.motor.C0 * rifleT
	end

	-- 4. Arms (UpperTorso space)
	local rShoulderT = readBase(st, j.rShoulder)
	local rElbowT = readBase(st, j.rElbow)
	local rWristT = readBase(st, j.rWrist)
	local lShoulderT = readBase(st, j.lShoulder)
	local lElbowT = readBase(st, j.lElbow)
	local lWristT = readBase(st, j.lWrist)
	if rifle and rifleFrame and st.arms > 0.001 then
		local rf = rifleFrame :: CFrame
		local s = rifle.scale
		local upperWorld = root.CFrame * upper

		-- Right hand on the pistol grip.
		local rHand = rf * CFrame.new(0, -0.1 * s, 0.08 * s) * GRIP_TILT
		local r1, r2, r3 = solveTwoBone(
			j.rShoulder.C0,
			j.rShoulder,
			j.rElbow,
			j.rWrist,
			jointForHand(j.rWrist, rHand),
			Vector3.new(0.6, -1, 0.3),
			rHand
		)
		rShoulderT = rShoulderT:Lerp(r1, st.arms)
		rElbowT = rElbowT:Lerp(r2, st.arms)
		rWristT = rWristT:Lerp(r3 or CFrame.identity, st.arms)

		-- Left hand: support grip, magazine while reloading, out for balance on a wall, reaching for
		-- the anchor while grappling.
		local supportPos = rf * (rifle.support - Vector3.new(0, 0.08 * s, 0))
		local fingers = (rf.LookVector + rf.RightVector * 0.4).Unit
		local lHand = CFrame.fromMatrix(supportPos, rf.UpVector, -fingers)
		local target = jointForHand(j.lWrist, lHand)

		local pull = math.sin(st.reloadClock * math.pi / math.max(T.ReloadCycle, 0.1)) ^ 2 * T.ReloadPull
		local magPos = rf * (rifle.magWell - Vector3.new(0, pull, 0))
		target = target:Lerp(magPos + Vector3.new(0, 0.15 * s, 0), st.reload)

		local shoulderPos = j.lShoulder.C0.Position
		local reach = legLength(j.lShoulder, j.lElbow, j.lWrist)
		local wallDir = Vector3.new(-1, if st.wallSide > 0 then T.WallArmUp else -0.05, -0.35).Unit
		local wallW = st.wall * (1 - st.reload)
		target = target:Lerp(shoulderPos + wallDir * reach * 0.95, wallW)

		local gp = st.grapplePoint
		if gp and st.grapple > 0.001 then
			local shoulderWorld = upperWorld * shoulderPos
			local dir = upperWorld:VectorToObjectSpace(gp - shoulderWorld)
			if dir.Magnitude > 1e-3 then
				target = target:Lerp(shoulderPos + dir.Unit * reach * T.GrappleReach, st.grapple)
			end
		elseif st.grapple < 0.01 then
			st.grapplePoint = nil
		end
		local free = math.max(wallW, st.grapple)
		local l1, l2, l3 = solveTwoBone(
			j.lShoulder.C0,
			j.lShoulder,
			j.lElbow,
			j.lWrist,
			target,
			Vector3.new(-0.6, -1, 0.2),
			lHand
		)
		local lWristIK = (l3 or CFrame.identity):Lerp(CFrame.identity, free)
		lShoulderT = lShoulderT:Lerp(l1, st.arms)
		lElbowT = lElbowT:Lerp(l2, st.arms)
		lWristT = lWristT:Lerp(lWristIK, st.arms)
	end

	-- 5. Legs (HumanoidRootPart space): tuck in the air, slide reach, planted feet while dipping.
	local legsT: { [string]: CFrame } = {}
	for _, name in { "rHip", "rKnee", "rAnkle", "lHip", "lKnee", "lAnkle" } do
		legsT[name] = readBase(st, j[name])
	end
	local legW = math.max(st.air, st.slide, math.clamp(st.land * 4, 0, 1))
	if legW > 0.001 then
		local lowerRest = j.root.C0 * j.root.C1:Inverse()
		for _, side in { "r", "l" } do
			local hip, knee, ankle = j[side .. "Hip"], j[side .. "Knee"], j[side .. "Ankle"]
			local lead = side == "r"
			local rest = legRestAnkle(lowerRest, hip, knee, ankle)
			local len = legLength(hip, knee, ankle)
			local hipFrame = lower * hip.C0

			local tuck = Vector3.new(0, len * T.AirTuck * (if lead then 1 else 0.75), -len * 0.15)
			local target = rest + tuck * st.air

			-- Slide: ankles on the raised floor, lead leg straight forward, trailing leg tucked.
			local ankleY = rest.Y + st.slideDrop
			local dv = math.max(0, hipFrame.Position.Y - ankleY)
			local fwd = math.sqrt(math.max(0, (len * T.SlideLeadReach) ^ 2 - dv * dv))
			local reachFwd = fwd * (if lead then 1 else T.SlideTuckReach)
			local slideTarget = Vector3.new(rest.X, ankleY, hipFrame.Position.Z - reachFwd)
			target = target:Lerp(slideTarget, st.slide)

			local pole = if lead then Vector3.new(0, 0.2, -1) else Vector3.new(0, 1, -0.6)
			local h1, h2 = solveTwoBone(hipFrame, hip, knee, ankle, target, pole, nil)
			legsT[side .. "Hip"] = legsT[side .. "Hip"]:Lerp(h1, legW)
			legsT[side .. "Knee"] = legsT[side .. "Knee"]:Lerp(h2, legW)
		end
	end

	-- 6. Write everything.
	write(st, j.root, off.root * baseRoot)
	write(st, j.waist, off.waist * baseWaist)
	write(st, j.neck, off.neck * baseNeck)
	write(st, j.rShoulder, rShoulderT)
	write(st, j.rElbow, rElbowT)
	write(st, j.rWrist, rWristT)
	write(st, j.lShoulder, lShoulderT)
	write(st, j.lElbow, lElbowT)
	write(st, j.lWrist, lWristT)
	for name, cf in legsT do
		write(st, j[name], cf)
	end
	if rifle then
		rifle.motor.Transform = rifleT
	end
end

--------------------------------------------------------------------------------------------------
-- Lifecycle

local function cleanup(character: Model)
	local st = states[character]
	if not st then
		return
	end
	states[character] = nil
	restore(st)
	for _, c in st.conns do
		c:Disconnect()
	end
	table.clear(st.conns)
end

local function track(player: Player, character: Model)
	cleanup(character)
	local st: CharState = {
		player = player,
		character = character,
		isLocal = player == localPlayer,
		joints = nil,
		rifle = nil,
		base = {},
		written = {},
		sprint = 0,
		slide = 0,
		air = 0,
		wall = 0,
		grapple = 0,
		reload = 0,
		arms = 0,
		land = 0,
		landImpulse = 0,
		kick = 0,
		aimPitch = 0,
		slideDrop = 0,
		wallSide = 1,
		lastState = "Ground",
		grapplePoint = nil,
		aimDir = nil,
		aimUntil = 0,
		reloadClock = 0,
		defaultHip = 0,
		dead = false,
		heightReported = false,
		spawnedAt = os.clock(),
		conns = {},
	}
	states[character] = st

	local function onDied()
		st.dead = true
		restore(st)
	end
	local function hookHumanoid(h: Humanoid)
		table.insert(st.conns, h.Died:Connect(onDied))
		if h.Health <= 0 then
			onDied()
		end
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		hookHumanoid(humanoid)
	else
		local conn: RBXScriptConnection
		conn = character.ChildAdded:Connect(function(child)
			if child:IsA("Humanoid") then
				conn:Disconnect()
				hookHumanoid(child :: Humanoid)
			end
		end)
		table.insert(st.conns, conn)
	end
	table.insert(
		st.conns,
		character.AncestryChanged:Connect(function(_, parent)
			if parent == nil then
				cleanup(character)
			end
		end)
	)
end

local function watch(player: Player)
	player.CharacterAdded:Connect(function(character)
		track(player, character)
	end)
	player.CharacterRemoving:Connect(cleanup)
	if player.Character then
		track(player, player.Character)
	end
end

local function stateFor(player: Player): CharState?
	local character = player.Character
	return if character then states[character] else nil
end

local function step(dt: number)
	local frameDt = math.clamp(dt, 0, 0.1)
	local now = os.clock()
	for character, st in states do
		if character.Parent == nil then
			cleanup(character)
			continue
		end
		local ok, err = pcall(updateCharacter, st, frameDt, now)
		if not ok then
			warn(`[Karton] CharacterPoseController: {err}`)
			st.dead = true -- stop posing this character until it respawns
			pcall(restore, st)
		end
	end
end

function CharacterPoseController.Init(registry: { [string]: any })
	MovementController = registry.MovementController
	WeaponController = registry.WeaponController
end

function CharacterPoseController.Start()
	if started then
		return
	end
	started = true

	if WeaponController and WeaponController.Fired then
		WeaponController.Fired:Connect(function()
			local st = stateFor(localPlayer)
			if st then
				st.kick = 1
			end
		end)
	end
	local function onShot(shooter: unknown, origin: unknown, hitPoint: unknown)
		if typeof(shooter) ~= "Instance" or not (shooter :: Instance):IsA("Player") then
			return
		end
		local st = stateFor(shooter :: Player)
		if not st or st.isLocal then
			return
		end
		st.kick = 1
		if typeof(origin) == "Vector3" and typeof(hitPoint) == "Vector3" then
			local d = (hitPoint :: Vector3) - (origin :: Vector3)
			if d.Magnitude > 1e-3 then
				st.aimDir = d.Unit
				st.aimUntil = os.clock() + T.RemoteAimHold
			end
		end
	end
	Net.Event("ShotReplicate").OnClientEvent:Connect(onShot)

	Players.PlayerAdded:Connect(watch)
	Players.PlayerRemoving:Connect(function(player)
		for character, st in states do
			if st.player == player then
				cleanup(character)
			end
		end
	end)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	RunService.PreSimulation:Connect(step)
end

return CharacterPoseController
