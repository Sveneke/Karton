--!strict
--[[
	ShoulderArmModel (owner: karton-characters)

	Original low-poly robotic shoulder arm with a 3-finger claw, built from parts. No asset IDs,
	no animation assets: poses are computed procedurally and written to Motor6D.C0.

	Build(scale?) -> Model
	  Parts: "Mount" (PrimaryPart, back plate), "UpperSegment", "ForeSegment", "Claw",
	  "Finger1".."Finger3", plus welded decoration. Attachment "ClawTip" on "Claw" (cable origin,
	  LookVector = the way the claw points).
	  Joints (Motor6D): ShoulderJoint (Mount -> UpperSegment), ElbowJoint (Upper -> Fore),
	  WristJoint (Fore -> Claw), FingerJoint1..3 (Claw -> Finger). Decoration uses WeldConstraints.
	  Every part is Cosmetic: Massless, CanCollide/CanQuery/CanTouch false, tagged Tags.Cosmetic.

	Mount space matches the torso it sits on: -Z = character forward, +Y = up, +Z = out of the back.
	The arm folds flat down the back, swings out to the left and over the left shoulder, then the
	fore segment and claw aim at the grapple point and the wrist piston extends.

	Third person (server welds Mount to the upper back; every client poses it):
		local rig = ShoulderArmModel.GetRig(model)
		ShoulderArmModel.Pose(rig, deploy, targetWorld, extend, open)   -- each frame
	Viewmodel (camera space, anchored parts, motors disabled):
		ShoulderArmModel.PrepareAnchored(rig)
		ShoulderArmModel.PoseChain(rig, r1, r2, extend, open)
		ShoulderArmModel.ApplyAnchored(rig, mountWorldCFrame)
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local TagsModule = require(Shared.Tags)

local Tags = TagsModule.Tags

export type Rig = {
	model: Model,
	scale: number,
	mount: BasePart,
	upper: BasePart,
	fore: BasePart,
	claw: BasePart,
	fingers: { BasePart },
	shoulder: Motor6D,
	elbow: Motor6D,
	wrist: Motor6D,
	fingerMotors: { Motor6D },
	tip: Attachment,
}

local ShoulderArmModel = {}

-- Geometry at scale 1 (studs). TEMP look values.
local L1 = 1.1 -- upper segment length
local L2 = 1.0 -- fore segment length
local PALM = 0.24 -- claw palm depth
local FINGER = 0.36 -- finger length
local FINGER_RING = 0.11 -- finger hinge radius around the claw axis
local SHOULDER_PIVOT = Vector3.new(0, 0.12, 0.16) -- on the mount, out of the back
local ELBOW_STACK = 0.2 -- fore segment rides on top of the upper one so the fold lies flat
local WRIST_EXTEND = 0.35 -- piston travel when the claw fires
local FINGER_CLOSED = math.rad(-12)
local FINGER_OPEN = math.rad(38)

ShoulderArmModel.Colors = {
	Body = Color3.fromRGB(58, 60, 68),
	BodyLight = Color3.fromRGB(96, 100, 112),
	Accent = Color3.fromRGB(255, 214, 40),
	Light = Color3.fromRGB(255, 240, 170),
}

local function cosmetic(part: BasePart)
	part.Anchored = false
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.CastShadow = false
	part.Locked = true
	CollectionService:AddTag(part, Tags.Cosmetic)
end

local function weld(a: BasePart, b: BasePart)
	local w = Instance.new("WeldConstraint")
	w.Part0 = a
	w.Part1 = b
	w.Parent = b
end

local function motor(name: string, part0: BasePart, part1: BasePart, c1: CFrame): Motor6D
	local m = Instance.new("Motor6D")
	m.Name = name
	m.Part0 = part0
	m.Part1 = part1
	m.C1 = c1
	m.Parent = part0
	return m
end

-- Rotation whose LookVector is `dir`, with a stable fallback when dir is parallel to `up`.
local function frameFromDir(dir: Vector3, up: Vector3): CFrame
	local d = if dir.Magnitude > 1e-4 then dir.Unit else Vector3.new(0, 0, -1)
	local u = up
	if math.abs(d:Dot(u.Unit)) > 0.98 then
		u = if math.abs(d.Y) < 0.9 then Vector3.yAxis else Vector3.zAxis
	end
	return CFrame.lookAt(Vector3.zero, d, u)
end
ShoulderArmModel.FrameFromDir = frameFromDir

local function swing(a: CFrame, mid: CFrame, b: CFrame, t: number): CFrame
	if t < 0.5 then
		return a:Lerp(mid, t * 2)
	end
	return mid:Lerp(b, (t - 0.5) * 2)
end

local function smooth(t: number): number
	local x = math.clamp(t, 0, 1)
	return x * x * (3 - 2 * x)
end

-- Poses in mount space (rotations only).
local OUT = Vector3.new(0, 0, 1)
local FOLD_R1 = frameFromDir(Vector3.new(0.35, -1, 0), OUT)
local FOLD_R2 = frameFromDir(Vector3.new(-0.25, 1, 0), OUT)
local MID_R1 = frameFromDir(Vector3.new(-1, 0.35, 0.45), Vector3.yAxis)
local MID_R2 = frameFromDir(Vector3.new(-0.55, 0.7, 0.35), Vector3.yAxis)
local DEPLOY_R1 = frameFromDir(Vector3.new(-0.5, 1, -0.15), OUT) -- leans out past the head
local DEFAULT_AIM = Vector3.new(0.05, 0.15, -1).Unit

-- The claw part is a cylinder (length on X) turned to run along Z. CLAW_AXIS maps the claw frame
-- (-Z forward, centered on the palm) into the claw part's object space.
local ALONG_Z = CFrame.Angles(0, math.rad(90), 0)
local CLAW_AXIS = ALONG_Z:Inverse()

type ChainC0 = { shoulder: CFrame, elbow: CFrame, wrist: CFrame, fingers: { CFrame } }

local function chainC0(s: number, r1: CFrame, r2: CFrame, extend: number, open: number): ChainC0
	local angle = FINGER_CLOSED + (FINGER_OPEN - FINGER_CLOSED) * math.clamp(open, 0, 1)
	local fingers = {}
	for i = 1, 3 do
		local around = CFrame.Angles(0, 0, math.rad(120 * (i - 1)))
		fingers[i] = CLAW_AXIS
			* around
			* CFrame.new(0, FINGER_RING * s, -PALM / 2 * s)
			* CFrame.Angles(angle, 0, 0)
	end
	return {
		shoulder = CFrame.new(SHOULDER_PIVOT * s) * r1,
		elbow = CFrame.new(0, ELBOW_STACK * s, -L1 / 2 * s) * (r1:Inverse() * r2),
		wrist = CFrame.new(0, 0, -(L2 / 2 + math.clamp(extend, 0, 1) * WRIST_EXTEND) * s),
		fingers = fingers,
	}
end

local function segmentC1(s: number, length: number): CFrame
	return CFrame.new(0, 0, length / 2 * s)
end

local function clawC1(s: number): CFrame
	-- claw part = jointFrame * CFrame.new(0, 0, -PALM/2) * ALONG_Z  =>  C1 = inverse of that offset
	return (CFrame.new(0, 0, -PALM / 2 * s) * ALONG_Z):Inverse()
end

function ShoulderArmModel.Build(scale: number?): Model
	local s = scale or 1
	local C = ShoulderArmModel.Colors
	local V = Vector3.new
	local rad = math.rad

	local model = Instance.new("Model")
	model.Name = "KartonShoulderArm"
	model:SetAttribute("KartonScale", s)

	-- Folded pose, solved up front so every part is created where its joint will hold it.
	local c0 = chainC0(s, FOLD_R1, FOLD_R2, 0, 0)
	local mountCF = CFrame.identity
	local upperCF = mountCF * c0.shoulder * segmentC1(s, L1):Inverse()
	local foreCF = upperCF * c0.elbow * segmentC1(s, L2):Inverse()
	local clawCF = foreCF * c0.wrist * clawC1(s):Inverse()
	local clawFrame = clawCF * CLAW_AXIS -- -Z forward, palm centered
	local fingerCF = {}
	for i = 1, 3 do
		fingerCF[i] = clawCF * c0.fingers[i] * segmentC1(s, FINGER):Inverse()
	end

	-- `frame` is the group frame; `cf` is local to it in unscaled studs.
	local function part(
		name: string,
		frame: CFrame,
		size: Vector3,
		cf: CFrame,
		color: Color3,
		material: Enum.Material?,
		shape: Enum.PartType?
	): Part
		local p = Instance.new("Part")
		p.Name = name
		p.Shape = shape or Enum.PartType.Block
		p.Size = size * s
		p.CFrame = frame * (cf.Rotation + cf.Position * s)
		p.Color = color
		p.Material = material or Enum.Material.SmoothPlastic
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		cosmetic(p)
		p.Parent = model
		return p
	end

	local welds: { { BasePart } } = {}
	local function deco(base: BasePart, p: BasePart)
		table.insert(welds, { base, p })
	end

	-- Mount: back plate with a shoulder hub.
	local mount = part("Mount", mountCF, V(0.62, 0.72, 0.2), CFrame.identity, C.Body)
	model.PrimaryPart = mount
	deco(
		mount,
		part(
			"MountStripe",
			mountCF,
			V(0.64, 0.1, 0.22),
			CFrame.new(0, -0.22, 0),
			C.Accent,
			Enum.Material.Neon
		)
	)
	deco(
		mount,
		part(
			"ShoulderHub",
			mountCF,
			V(0.18, 0.34, 0.34),
			CFrame.new(SHOULDER_PIVOT) * ALONG_Z,
			C.BodyLight,
			nil,
			Enum.PartType.Cylinder
		)
	)

	-- Upper segment (length along -Z, joint at the +Z end).
	local upper = part("UpperSegment", upperCF, V(0.22, 0.22, L1), CFrame.identity, C.Body)
	deco(upper, part("UpperStripe", upperCF, V(0.24, 0.06, L1 * 0.6), CFrame.new(0, 0.09, -0.05), C.Accent))
	deco(
		upper,
		part(
			"ElbowCap",
			upperCF,
			V(0.3, 0.3, 0.3),
			CFrame.new(0, ELBOW_STACK * 0.5, -L1 / 2),
			C.BodyLight,
			nil,
			Enum.PartType.Ball
		)
	)

	-- Fore segment: slimmer, with a piston sleeve and a small light at the front.
	local fore = part("ForeSegment", foreCF, V(0.18, 0.18, L2), CFrame.identity, C.Body)
	deco(fore, part("ForeSleeve", foreCF, V(0.24, 0.24, 0.3), CFrame.new(0, 0, -L2 / 2 + 0.12), C.BodyLight))
	deco(
		fore,
		part(
			"ForeLight",
			foreCF,
			V(0.06, 0.06, 0.06),
			CFrame.new(0, 0.12, -L2 / 2 + 0.12),
			C.Light,
			Enum.Material.Neon
		)
	)

	-- Claw palm with a glowing ring and the piston rod behind it.
	local claw =
		part("Claw", clawCF, V(PALM, 0.34, 0.34), CFrame.identity, C.Body, nil, Enum.PartType.Cylinder)
	deco(
		claw,
		part(
			"ClawRing",
			clawFrame,
			V(0.05, 0.36, 0.36),
			CFrame.new(0, 0, -PALM / 2) * ALONG_Z,
			C.Accent,
			Enum.Material.Neon,
			Enum.PartType.Cylinder
		)
	)
	deco(
		claw,
		part(
			"WristRod",
			clawFrame,
			V(0.08, 0.08, WRIST_EXTEND + 0.1),
			CFrame.new(0, 0, PALM / 2 + (WRIST_EXTEND + 0.1) / 2),
			C.BodyLight
		)
	)

	local tip = Instance.new("Attachment")
	tip.Name = "ClawTip"
	tip.CFrame = CLAW_AXIS * CFrame.new(0, 0, (-PALM / 2 - FINGER * 0.8) * s)
	tip.Parent = claw

	-- Fingers: a hinged bar with an inward-bent tip.
	local fingers: { BasePart } = {}
	for i = 1, 3 do
		local f = part(`Finger{i}`, fingerCF[i], V(0.08, 0.08, FINGER), CFrame.identity, C.BodyLight)
		deco(
			f,
			part(
				`FingerTip{i}`,
				fingerCF[i],
				V(0.07, 0.07, 0.18),
				CFrame.new(0, -0.04, -FINGER / 2 - 0.06) * CFrame.Angles(rad(-35), 0, 0),
				C.Accent
			)
		)
		fingers[i] = f
	end

	-- Joints last, once every part sits in the folded pose.
	for _, pair in welds do
		weld(pair[1], pair[2])
	end
	local shoulder = motor("ShoulderJoint", mount, upper, segmentC1(s, L1))
	shoulder.C0 = c0.shoulder
	local elbow = motor("ElbowJoint", upper, fore, segmentC1(s, L2))
	elbow.C0 = c0.elbow
	local wrist = motor("WristJoint", fore, claw, clawC1(s))
	wrist.C0 = c0.wrist
	for i, f in fingers do
		local m = motor(`FingerJoint{i}`, claw, f, segmentC1(s, FINGER))
		m.C0 = c0.fingers[i]
	end

	return model
end

function ShoulderArmModel.GetRig(model: Model): Rig?
	local mount = model:FindFirstChild("Mount")
	local upper = model:FindFirstChild("UpperSegment")
	local fore = model:FindFirstChild("ForeSegment")
	local claw = model:FindFirstChild("Claw")
	if
		not (mount and mount:IsA("BasePart"))
		or not (upper and upper:IsA("BasePart"))
		or not (fore and fore:IsA("BasePart"))
		or not (claw and claw:IsA("BasePart"))
	then
		return nil
	end
	local shoulder = mount:FindFirstChild("ShoulderJoint")
	local elbow = upper:FindFirstChild("ElbowJoint")
	local wrist = fore:FindFirstChild("WristJoint")
	local tip = claw:FindFirstChild("ClawTip")
	if
		not (shoulder and shoulder:IsA("Motor6D"))
		or not (elbow and elbow:IsA("Motor6D"))
		or not (wrist and wrist:IsA("Motor6D"))
		or not (tip and tip:IsA("Attachment"))
	then
		return nil
	end
	local fingers: { BasePart } = {}
	local fingerMotors: { Motor6D } = {}
	for i = 1, 3 do
		local f = model:FindFirstChild(`Finger{i}`)
		local m = claw:FindFirstChild(`FingerJoint{i}`)
		if not (f and f:IsA("BasePart")) or not (m and m:IsA("Motor6D")) then
			return nil
		end
		fingers[i] = f
		fingerMotors[i] = m
	end
	local scaleAttr = model:GetAttribute("KartonScale")
	return {
		model = model,
		scale = if type(scaleAttr) == "number" then scaleAttr else 1,
		mount = mount,
		upper = upper,
		fore = fore,
		claw = claw,
		fingers = fingers,
		shoulder = shoulder,
		elbow = elbow,
		wrist = wrist,
		fingerMotors = fingerMotors,
		tip = tip,
	}
end

-- Low level: r1 / r2 are the upper / fore segment rotations in mount space.
function ShoulderArmModel.PoseChain(rig: Rig, r1: CFrame, r2: CFrame, extend: number, open: number)
	local c0 = chainC0(rig.scale, r1, r2, extend, open)
	rig.shoulder.C0 = c0.shoulder
	rig.elbow.C0 = c0.elbow
	rig.wrist.C0 = c0.wrist
	for i, m in rig.fingerMotors do
		m.C0 = c0.fingers[i]
	end
end

--[[
	High level third-person pose.
	deploy 0 = folded flat on the back, 1 = over the shoulder aiming at targetWorld (or forward).
	extend 0..1 = wrist piston, open 0..1 = finger spread.
]]
function ShoulderArmModel.Pose(rig: Rig, deploy: number, targetWorld: Vector3?, extend: number, open: number)
	local t = smooth(deploy)
	local s = rig.scale
	local aim = DEFAULT_AIM
	if targetWorld then
		local mountCF = rig.mount.CFrame
		local elbowLocal = SHOULDER_PIVOT * s
			+ DEPLOY_R1.LookVector * (L1 * s)
			+ DEPLOY_R1.UpVector * (ELBOW_STACK * s)
		local toTarget = mountCF:PointToObjectSpace(targetWorld) - elbowLocal
		if toTarget.Magnitude > 1e-3 then
			aim = toTarget.Unit
			-- Never aim back through the body: clamp how far behind the shoulder the claw may point.
			if aim.Z > 0.35 then
				aim = Vector3.new(aim.X, aim.Y, 0.35).Unit
			end
		end
	end
	local deployR2 = frameFromDir(aim, Vector3.yAxis)
	local r1 = swing(FOLD_R1, MID_R1, DEPLOY_R1, t)
	local r2 = swing(FOLD_R2, MID_R2, deployR2, t)
	ShoulderArmModel.PoseChain(rig, r1, r2, extend * t, open)
end

-- Viewmodel helpers: drive every jointed part by CFrame (no physics solve needed under the camera).
function ShoulderArmModel.PrepareAnchored(rig: Rig)
	rig.shoulder.Enabled = false
	rig.elbow.Enabled = false
	rig.wrist.Enabled = false
	for _, m in rig.fingerMotors do
		m.Enabled = false
	end
	rig.mount.Anchored = true
	rig.upper.Anchored = true
	rig.fore.Anchored = true
	rig.claw.Anchored = true
	for _, f in rig.fingers do
		f.Anchored = true
	end
end

function ShoulderArmModel.ApplyAnchored(rig: Rig, mountCF: CFrame)
	local function place(m: Motor6D, part0CF: CFrame): CFrame
		return part0CF * m.C0 * m.C1:Inverse()
	end
	rig.mount.CFrame = mountCF
	local upperCF = place(rig.shoulder, mountCF)
	rig.upper.CFrame = upperCF
	local foreCF = place(rig.elbow, upperCF)
	rig.fore.CFrame = foreCF
	local clawCF = place(rig.wrist, foreCF)
	rig.claw.CFrame = clawCF
	for i, f in rig.fingers do
		f.CFrame = place(rig.fingerMotors[i], clawCF)
	end
end

return ShoulderArmModel
