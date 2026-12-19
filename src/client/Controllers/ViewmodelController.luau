--!strict
--[[
	ViewmodelController (owner: karton-characters)

	First-person viewmodel under workspace.CurrentCamera, built from parts (no asset IDs, no
	animation assets; procedural poses only):
	  - Rifle (RifleModel) low on the right with a light blue sleeve, angled slightly inward.
	  - Shoulder arm (ShoulderArmModel) that swings in from the upper-left edge while the grapple
	    is Deploying/Attached, aims its claw toward the anchor (clamped so it stays on the left),
	    fires a local cable to MovementController.Grapple.Point and retracts out of view.
	Both stay out of the screen center so the reticle is never covered.

	Placement is in camera space, scaled with tan(FOV/2) so the screen placement holds at any FOV
	and aspect (ultrawide only adds empty space at the sides).

	Public API:
	  ViewmodelController.GetMuzzleWorldPosition(): Vector3?  -- rifle Muzzle attachment, nil when hidden
	  ViewmodelController.IsActive(): boolean                 -- viewmodel shown (first person, alive)

	Reads: MovementController.State / Grapple / GetSpeed() / Landed (when present), WeaponController.Fired /
	Reloading, CameraController.GetCameraCFrame() when available. Every smoothing is time based
	(exp(-dt / tau) or per-second rates), so it looks the same at 10 and 60 FPS. Kick, bob, sway and the
	landing dip only move the viewmodel, never the camera or the aim.
	Bound once to RenderStep "KartonViewmodel" at Camera + 2 (after the camera's Post step). Hidden on death, rebuilt on CharacterAdded.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Movement = require(Shared.Config.Movement)
local RifleModel = require(Shared.Equipment.RifleModel)
local ShoulderArmModel = require(Shared.Equipment.ShoulderArmModel)
local TagsModule = require(Shared.Tags)
local TeamColors = require(Shared.Config.Teams)
local WeaponTuning = require(Shared.Config.WeaponTuning)

local Tags = TagsModule.Tags

local RENDER_STEP = "KartonViewmodel"

-- TEMP feel values (Build 01). Camera space: +X right, +Y up, -Z forward; positions are for a
-- 70 degree vertical FOV and scale with tan(FOV/2).
local TUNING = {
	ReferenceFov = 70,
	FovScaleMin = 0.8,
	FovScaleMax = 1.8,
	RifleScale = 0.45,
	RiflePos = Vector3.new(0.62, -0.6, -1.3),
	RifleYawDeg = 4, -- barrel turned slightly toward the center
	ArmScale = 0.5,
	ArmHiddenPivot = Vector3.new(-1.35, 1.15, 0.4), -- behind the camera plane, out of view
	ArmShownPivot = Vector3.new(-1.05, 0.72, -0.5),
	ArmAimMaxDeg = 28, -- how far the claw may turn from its rest direction toward the anchor
	FirstPersonMaxDistance = 1.5, -- camera within this of the head counts as first person
	BobAmount = 0.03,
	BobFrequency = 9, -- radians per second at walk speed
	SwayAmount = 0.01, -- TEMP studs of trail per radian/second of camera turn (frame-rate independent)
	SwayMax = 0.08, -- studs; keeps the rifle out of the screen center on fast flicks
	SwaySmoothing = 0.08, -- seconds
	PoseSmoothing = 0.1, -- seconds
	RecoilBack = 0.07,
	RecoilPitchDeg = 2.5,
	RecoilMax = 2,
	RecoilRecovery = 16, -- per second (exponential)
	ReloadSmoothing = 0.12,
	LandDip = 0.06, -- studs at a full landing (TEMP)
	LandMinSpeed = 15, -- TEMP downward studs/s for any dip (MovementController.Landed)
	LandFullSpeed = 80, -- TEMP downward studs/s for the full dip
	LandRecovery = 6, -- per second (linear, so it is the same at any frame rate)
	FoldTime = 0.18,
	CableColor = Color3.fromRGB(255, 226, 120),
}

type Pose = { offset: Vector3, pitch: number, roll: number }

-- Per-state rifle pose offsets (TEMP). Pitch/roll in degrees.
local STATE_POSES: { [string]: Pose } = {
	Ground = { offset = Vector3.zero, pitch = 0, roll = 0 },
	Sprint = { offset = Vector3.new(0.04, -0.05, 0.05), pitch = -6, roll = 4 },
	Slide = { offset = Vector3.new(0.05, -0.06, 0.04), pitch = 0, roll = 10 },
	Air = { offset = Vector3.new(0, 0.02, 0), pitch = 2, roll = 0 },
	WallRun = { offset = Vector3.new(0.02, -0.02, 0), pitch = 0, roll = 6 },
	Grapple = { offset = Vector3.new(0.02, 0.01, 0.02), pitch = 3, roll = -3 },
}

local ViewmodelController = {
	Priority = 40,
}

local player = Players.LocalPlayer
local MovementController: any = nil
local WeaponController: any = nil
local CameraController: any = nil

local bound = false
local warned = false

-- Per-character
local model: Model? = nil
local rifleGrip: BasePart? = nil
local gripOffset = CFrame.identity -- rifle frame -> grip part
local muzzle: Attachment? = nil
local armRig: ShoulderArmModel.Rig? = nil
local cable: Beam? = nil
local cableAnchor: Attachment? = nil
local humanoid: Humanoid? = nil
local head: BasePart? = nil
local alive = false
local visible = false
local charConns: { RBXScriptConnection } = {}

-- Animation state
local bobPhase = 0
local sway = Vector2.zero
local lastLook: Vector3? = nil
local poseOffset = Vector3.zero
local posePitch = 0
local poseRoll = 0
local recoil = 0
local reload = 0
local land = 0
local lastState = "Ground"
local hasLanded = false -- MovementController.Landed drives the dip (else: state-change fallback)
local deploy = 0
local cableOut = 0
local lastPoint: Vector3? = nil

local function expAlpha(dt: number, tau: number): number
	return 1 - math.exp(-dt / math.max(tau, 1e-3))
end

local function cosmeticExtra(p: Part)
	p.Anchored = false
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Massless = true
	p.CastShadow = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	CollectionService:AddTag(p, Tags.Cosmetic)
end

local function destroyModel()
	if model then
		model:Destroy()
	end
	model = nil
	rifleGrip = nil
	muzzle = nil
	armRig = nil
	cable = nil
	if cableAnchor then
		cableAnchor:Destroy()
	end
	cableAnchor = nil
	visible = false
	deploy = 0
	cableOut = 0
	lastPoint = nil
	recoil = 0
	reload = 0
	land = 0
end

local function buildModel()
	destroyModel()
	local root = Instance.new("Model")
	root.Name = "KartonViewmodel"

	-- Rifle with a light blue sleeve (the local player is always "friendly" to themselves).
	local rifle = RifleModel.Build(TUNING.RifleScale)
	rifle.Name = "Rifle"
	local grip = rifle.PrimaryPart :: BasePart
	local gripAtt = grip:FindFirstChild(WeaponTuning.GripAttachmentName) :: Attachment
	local muzzleAtt = grip:FindFirstChild(WeaponTuning.MuzzleAttachmentName) :: Attachment
	-- At build time the rifle frame is the world origin, so sleeve parts are placed in rifle space.
	local glove = Instance.new("Part")
	glove.Name = "Glove"
	glove.Size = Vector3.new(0.17, 0.2, 0.22)
	glove.CFrame = CFrame.new(0.03, -0.03, 0.04)
	glove.Color = Color3.fromRGB(40, 42, 48)
	glove.Material = Enum.Material.SmoothPlastic
	cosmeticExtra(glove)
	glove.Parent = rifle
	local sleeveDir = Vector3.new(0.3, -0.35, 1).Unit
	local sleeveStart = Vector3.new(0.05, -0.08, 0.14)
	local sleeve = Instance.new("Part")
	sleeve.Name = "Sleeve"
	sleeve.Size = Vector3.new(0.2, 0.2, 1.1)
	sleeve.CFrame = CFrame.lookAt(sleeveStart + sleeveDir * 0.55, sleeveStart + sleeveDir * 2)
	sleeve.Color = TeamColors.Friendly.Color
	sleeve.Material = Enum.Material.SmoothPlastic
	cosmeticExtra(sleeve)
	sleeve.Parent = rifle
	for _, p in { glove, sleeve } do
		local w = Instance.new("WeldConstraint")
		w.Part0 = grip
		w.Part1 = p
		w.Parent = p
	end
	grip.Anchored = true -- the rest follow through their WeldConstraints
	rifle.Parent = root

	-- Shoulder arm driven by CFrame (no physics solve needed under the camera).
	local arm = ShoulderArmModel.Build(TUNING.ArmScale)
	arm.Name = "Arm"
	local rig = ShoulderArmModel.GetRig(arm)
	if rig then
		ShoulderArmModel.PrepareAnchored(rig)
	end
	arm.Parent = root

	local beam = Instance.new("Beam")
	beam.Name = "Cable"
	beam.Color = ColorSequence.new(TUNING.CableColor)
	beam.LightEmission = 0.4
	beam.Width0 = 0.025
	beam.Width1 = 0.1
	beam.FaceCamera = true
	beam.Segments = 1
	beam.Enabled = false
	beam.Parent = root
	local anchor = Instance.new("Attachment")
	anchor.Name = "KartonViewmodelCableAnchor"
	anchor.Parent = Workspace.Terrain
	beam.Attachment1 = anchor
	if rig then
		beam.Attachment0 = rig.tip
	end

	model = root
	rifleGrip = grip
	gripOffset = gripAtt.CFrame:Inverse()
	muzzle = muzzleAtt
	armRig = rig
	cable = beam
	cableAnchor = anchor
end

local function onCharacterAdded(character: Model)
	for _, c in charConns do
		c:Disconnect()
	end
	table.clear(charConns)
	destroyModel()
	alive = false
	humanoid = nil
	head = nil

	local hum = character:WaitForChild("Humanoid", 10)
	if player.Character ~= character or not hum or not hum:IsA("Humanoid") then
		return
	end
	humanoid = hum
	local h = character:WaitForChild("Head", 10)
	if player.Character ~= character then
		return
	end
	head = if h and h:IsA("BasePart") then h else nil
	alive = hum.Health > 0
	table.insert(
		charConns,
		hum.Died:Connect(function()
			alive = false
			destroyModel()
		end)
	)
	if alive then
		buildModel()
	end
end

local function cameraCFrame(camera: Camera): CFrame
	if CameraController and type(CameraController.GetCameraCFrame) == "function" then
		local ok, cf = pcall(CameraController.GetCameraCFrame)
		if ok and typeof(cf) == "CFrame" then
			return cf
		end
	end
	return camera.CFrame
end

local function setVisible(camera: Camera?, on: boolean)
	local m = model
	if not m then
		visible = false
		return
	end
	if on and camera then
		if m.Parent ~= camera then
			m.Parent = camera
		end
	elseif m.Parent ~= nil then
		m.Parent = nil
	end
	visible = on and camera ~= nil
end

local function clampToward(base: Vector3, aim: Vector3, maxDeg: number): Vector3
	local angle = math.acos(math.clamp(base:Dot(aim), -1, 1))
	local maxRad = math.rad(maxDeg)
	if angle <= maxRad or angle < 1e-4 then
		return aim
	end
	return base:Lerp(aim, maxRad / angle).Unit
end

local REST_DIR_1 = Vector3.new(0.35, -0.25, -1).Unit
local REST_DIR_2 = Vector3.new(0.12, -0.12, -1).Unit
local HIDDEN_DIR = Vector3.new(-0.3, 0.6, 0.5).Unit
local HIDDEN_R = ShoulderArmModel.FrameFromDir(HIDDEN_DIR, Vector3.yAxis)
local SHOWN_R1 = ShoulderArmModel.FrameFromDir(REST_DIR_1, Vector3.yAxis)

local function step(dt: number)
	local camera = Workspace.CurrentCamera
	local hum = humanoid
	if not model and alive and hum and hum.Health > 0 then
		buildModel()
	end
	if not camera or not model or not alive or not hum or hum.Health <= 0 then
		setVisible(camera, false)
		return
	end
	local camCF = cameraCFrame(camera)
	local h = head
	local firstPerson = true
	if h then
		-- CameraController moves the eye with Humanoid.CameraOffset (slide smoothing); account for it.
		local rootPart = hum.RootPart
		local offset = if rootPart
			then rootPart.CFrame:VectorToWorldSpace(hum.CameraOffset)
			else hum.CameraOffset
		firstPerson = (camCF.Position - (h.Position + offset)).Magnitude <= TUNING.FirstPersonMaxDistance
	end
	if not firstPerson then
		setVisible(camera, false)
		if cable then
			cable.Enabled = false
		end
		return
	end
	setVisible(camera, true)

	local k = math.clamp(
		math.tan(math.rad(camera.FieldOfView) / 2) / math.tan(math.rad(TUNING.ReferenceFov) / 2),
		TUNING.FovScaleMin,
		TUNING.FovScaleMax
	)
	local function place(v: Vector3): Vector3
		return Vector3.new(v.X * k, v.Y * k, v.Z)
	end

	-- Movement inputs
	local state: string = if MovementController then MovementController.State else "Ground"
	local speed: number = if MovementController then MovementController.GetSpeed() else 0
	local onGround = state == "Ground" or state == "Sprint" or state == "Slide"
	if not hasLanded and lastState == "Air" and onGround then
		land = 1
	end
	lastState = state
	land = math.max(0, land - dt * TUNING.LandRecovery)

	-- Bob (only with feet on something)
	local grounded = state == "Ground" or state == "Sprint" or state == "WallRun"
	local speedAlpha = math.clamp(speed / math.max(Movement.SprintSpeed, 1), 0, 1)
	if grounded and speed > 1 then
		bobPhase += dt * TUNING.BobFrequency * math.max(speed / math.max(Movement.WalkSpeed, 1), 0.5)
	end
	local bobAmp = if grounded then TUNING.BobAmount * speedAlpha else 0
	local bob = Vector3.new(math.sin(bobPhase) * bobAmp, -math.abs(math.cos(bobPhase)) * bobAmp, 0)

	-- Sway: the viewmodel trails camera rotation a little. Uses the turn RATE (per second), so a
	-- 10 FPS frame with a big look delta sways as much as six 60 FPS frames, not six times more.
	local look = camCF.LookVector
	local swayTarget = Vector2.zero
	if lastLook and dt > 1e-4 then
		local d = camCF:VectorToObjectSpace(lastLook) / dt
		swayTarget = Vector2.new(
			math.clamp(d.X * TUNING.SwayAmount, -TUNING.SwayMax, TUNING.SwayMax),
			math.clamp(d.Y * TUNING.SwayAmount, -TUNING.SwayMax, TUNING.SwayMax)
		)
	end
	lastLook = look
	sway = sway:Lerp(swayTarget, expAlpha(dt, TUNING.SwaySmoothing))

	-- State pose
	local target = STATE_POSES[state] or STATE_POSES.Ground
	local a = expAlpha(dt, TUNING.PoseSmoothing)
	poseOffset = poseOffset:Lerp(target.offset, a)
	posePitch += (target.pitch - posePitch) * a
	poseRoll += (target.roll - poseRoll) * a

	-- Recoil and reload
	recoil *= math.exp(-dt * TUNING.RecoilRecovery)
	local reloading = WeaponController ~= nil and WeaponController.Reloading == true
	reload += ((if reloading then 1 else 0) - reload) * expAlpha(dt, TUNING.ReloadSmoothing)

	-- Rifle: every offset pushes down/right/back, away from the center.
	local swayOffset = Vector3.new(sway.X, sway.Y, 0)
	local rifleOffset = place(TUNING.RiflePos)
		+ bob
		+ swayOffset
		+ poseOffset
		+ Vector3.new(0.05 * reload, -0.25 * reload - TUNING.LandDip * land, TUNING.RecoilBack * recoil)
	local pitch = posePitch + TUNING.RecoilPitchDeg * recoil - 20 * reload
	local roll = poseRoll + 30 * reload
	local rifleCF = camCF
		* CFrame.new(rifleOffset)
		* CFrame.Angles(math.rad(pitch), math.rad(TUNING.RifleYawDeg), math.rad(-roll))
	local grip = rifleGrip
	if grip then
		grip.CFrame = rifleCF * gripOffset
	end

	-- Shoulder arm and cable (timeline matches ShoulderArmController).
	local g = if MovementController then MovementController.Grapple else nil
	local phase: string = if g then g.Phase else "Idle"
	local point: Vector3? = if g then g.Point else nil
	local active = phase == "Deploying" or phase == "Attached"
	if point then
		lastPoint = point
	end
	local cfg = Movement.Grapple
	if active and lastPoint then
		if deploy > 0.6 then
			cableOut = math.min(1, cableOut + dt * 1.5 / math.max(cfg.DeployTime, 0.05))
		end
	else
		cableOut = math.max(0, cableOut - dt / math.max(cfg.RetractTime, 0.05))
	end
	if active or cableOut > 0 then
		deploy = math.min(1, deploy + dt / math.max(cfg.DeployTime, 0.05))
	else
		deploy = math.max(0, deploy - dt / TUNING.FoldTime)
		if cableOut <= 0 then
			lastPoint = nil
		end
	end

	local rig = armRig
	if rig then
		local t = deploy * deploy * (3 - 2 * deploy)
		local pivot = place(TUNING.ArmHiddenPivot):Lerp(place(TUNING.ArmShownPivot), t)
			+ bob * 0.5
			+ swayOffset * 0.7
		local mountCF = camCF * CFrame.new(pivot)
		-- Fore segment aims at the anchor from the elbow, clamped so the claw stays on the left.
		local s = rig.scale
		local elbowLocal = pivot + REST_DIR_1 * (1.1 * s)
		local aimDir = REST_DIR_2
		local p = lastPoint
		if p then
			local toAnchor = camCF:PointToObjectSpace(p) - elbowLocal
			if toAnchor.Magnitude > 1e-3 then
				aimDir = clampToward(REST_DIR_2, toAnchor.Unit, TUNING.ArmAimMaxDeg)
			end
		end
		local shownR2 = ShoulderArmModel.FrameFromDir(aimDir, Vector3.yAxis)
		local r1 = HIDDEN_R:Lerp(SHOWN_R1, t)
		local r2 = HIDDEN_R:Lerp(shownR2, t)
		local open = if active then 1 else cableOut
		ShoulderArmModel.PoseChain(rig, r1, r2, if active then t else cableOut, open)
		ShoulderArmModel.ApplyAnchored(rig, mountCF)

		local beam = cable
		local anchor = cableAnchor
		if beam and anchor and p and cableOut > 0 then
			anchor.WorldPosition = rig.tip.WorldPosition:Lerp(p, cableOut)
			beam.Enabled = true
		elseif beam then
			beam.Enabled = false
		end
	end
end

function ViewmodelController.GetMuzzleWorldPosition(): Vector3?
	local m = muzzle
	if not visible or not m or not m.Parent then
		return nil
	end
	return m.WorldPosition
end

function ViewmodelController.IsActive(): boolean
	return visible
end

function ViewmodelController.Init(registry: { [string]: any })
	MovementController = registry.MovementController
	WeaponController = registry.WeaponController
	CameraController = registry.CameraController
end

function ViewmodelController.Start()
	if bound then
		return
	end
	bound = true
	if WeaponController and WeaponController.Fired then
		WeaponController.Fired:Connect(function()
			recoil = math.min(recoil + 1, TUNING.RecoilMax)
		end)
	end
	if MovementController and MovementController.Landed then
		hasLanded = true
		MovementController.Landed:Connect(function(downSpeed: number?)
			if type(downSpeed) ~= "number" then
				return
			end
			local span = math.max(1, TUNING.LandFullSpeed - TUNING.LandMinSpeed)
			local t = math.clamp((downSpeed - TUNING.LandMinSpeed) / span, 0, 1)
			land = math.max(land, t)
		end)
	end
	RunService:BindToRenderStep(RENDER_STEP, Enum.RenderPriority.Camera.Value + 2, function(dt: number)
		local ok, err = pcall(step, dt)
		if not ok and not warned then
			warned = true -- once; a per-frame warning would flood Output
			warn(`[Karton] ViewmodelController: {err}`)
		end
	end)
	player.CharacterAdded:Connect(onCharacterAdded)
	if player.Character then
		task.spawn(onCharacterAdded, player.Character)
	end
end

return ViewmodelController
