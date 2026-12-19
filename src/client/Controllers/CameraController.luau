--!strict
--[[
	CameraController (owner: karton-presentation)

	The one owner of camera updates: first person, FOV, wallrun roll, shot kick, landing dip, the slide
	height smoothing and the low-ceiling guard. Everything else reads the camera; nothing else writes it.

	Public API (BUILD01_INTERFACES / BUILD02_INTERFACES):
	  CameraController.GetAimRay(): Ray          -- unit-direction ray through the exact viewport center
	  CameraController.GetCameraCFrame(): CFrame -- the CFrame rendered this frame (kick, roll, dip included)
	  CameraController.SetRollScale(scale)       -- 0..1 multiplier on Tuning.WallrunRollDeg (settings menu)
	  CameraController.Tuning                    -- TEMP knobs; WallrunRollDeg is the roll knob

	How the effects stay off the aim point:
	  - Two render steps, bound once in Start and never rebound:
	      "KartonCameraPre"  at Camera - 1: removes last frame's offset from Camera.CFrame and sets
	                                        Humanoid.CameraOffset (slide smoothing, ceiling limit) before
	                                        Roblox's camera runs.
	      "KartonCameraPost" at Camera + 1: applies this frame's offset (kick, roll, dip, ceiling push) and
	                                        FOV after Roblox's camera.
	    Roblox's camera never sees our offsets, so nothing accumulates into the player's look direction:
	    when the kick recovers, the aim is exactly where the mouse put it.
	  - Roll (about the look axis), FOV (symmetric frustum) and translations (dip, ceiling push) never
	    move the center ray. Only the kick tilts it briefly, and the reticle sits at the viewport center,
	    so reticle and shot always agree, at any frame rate.
	  - GetAimRay/GetCameraCFrame compute this frame's offset even when called before the Post step
	    (WeaponController also binds at Camera + 1), using the same function the Post step uses.

	Low ceilings (slide under the beam): an upward spherecast from the root (and from a point a little
	ahead along the velocity) limits how high the eye may sit, eased in quickly through CameraOffset. A hard
	check in the Post step then pushes the final camera down if anything is still within CeilingClearance.
	Wallrun roll is a pure rotation about the eye, so it never moves the camera toward the wall.

	Every smoothing uses exp(-dt / tau), so the feel is the same at 10 and 60 FPS.

	Death and respawn: per-character state lives in `charConns` and is rebuilt on CharacterAdded.
	The render steps and signal connections are made exactly once.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local CollectionService = game:GetService("CollectionService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local TagsModule = require(Shared.Tags)
local Movement = require(Shared.Config.Movement)

-- TEMP camera feel values. Provisional, tune after playtesting. Set any *Deg / dip to 0 to disable.
local TUNING = {
	BaseFov = 80, -- TEMP
	SpeedFovMax = 12, -- TEMP extra degrees at FovFullSpeed
	FovStartSpeed = Movement.WalkSpeed, -- no kick at walking speed
	FovFullSpeed = 90, -- TEMP studs/s where the kick is full (grapple pull speed)
	FovSmoothing = 0.18, -- TEMP seconds (time constant)
	WallrunRollDeg = 5, -- TEMP the camera roll knob; 0 disables roll (SetRollScale multiplies it)
	RollSmoothing = 0.12, -- TEMP seconds
	WallProbeDistance = Movement.Wallrun.DetectDistance + 2.5,
	KickPitchDeg = 0.3, -- TEMP per shot (recovers fully; never moves the aim permanently)
	KickMaxDeg = 1.2, -- TEMP cap while spraying
	KickRecovery = 0.07, -- TEMP seconds (time constant back to zero)
	LandDipMax = 0.22, -- TEMP studs the eye dips on a hard landing (0 disables)
	LandMinSpeed = 18, -- TEMP downward studs/s below which there is no dip
	LandFullSpeed = 90, -- TEMP downward studs/s for the full dip
	LandAttack = 0.035, -- TEMP seconds: how fast the eye drops
	LandRecovery = 0.11, -- TEMP seconds: how fast it comes back
	SlideSmoothing = 0.07, -- TEMP seconds (time constant) of the eased slide drop
	SlideSmoothWindow = 0.35, -- seconds after a HipHeight drop during which the view is eased
	SlideMaxOffset = 3, -- studs, safety clamp
	EyeHeightAdjust = 0, -- TEMP studs added to Roblox's default eye height (thin/tall rig check; see report)
	CeilingClearance = 0.25, -- TEMP studs kept between the eye and any ceiling (near plane is 0.1 studs)
	CeilingProbeRadius = 0.45, -- TEMP sphere radius of the upward probe from the root
	CeilingProbeUp = 3.5, -- studs probed above the root center
	CeilingLookAhead = 0.12, -- TEMP seconds of horizontal velocity probed ahead (lower before arriving)
	CeilingLookAheadMax = 5, -- studs
	CeilingDownTau = 0.03, -- TEMP seconds to ease the eye down under a ceiling
	CeilingUpTau = 0.1, -- TEMP seconds to ease it back up
	CeilingHardRadius = 0.3, -- TEMP sphere radius of the final safety check around the eye
	MinEyeAboveRoot = 0.2, -- studs: never push the eye below the root center plus this
}

local PRE_STEP = "KartonCameraPre"
local POST_STEP = "KartonCameraPost"

local CameraController = {
	Priority = 5, -- before Weapon (30) so GetAimRay exists early; it is safe to call any time
	Tuning = TUNING,
}

local player = Players.LocalPlayer
local MovementController: any = nil
local WeaponController: any = nil

-- Per-character state
local charConns: { RBXScriptConnection } = {}
local humanoid: Humanoid? = nil
local root: BasePart? = nil
local alive = false
local lastHipHeight = 0
local dropAmount = 0 -- studs of HipHeight drop being eased (0 = none)
local dropStartY = 0
local dropStartAt = 0
local naturalEye: number? = nil -- measured eye height above the root center without our CameraOffset
local ceilingLimit = TUNING.SlideMaxOffset -- smoothed max CameraOffset.Y allowed by the ceiling
local eyeChecked = false

-- Effect state
local rollScale = 1
local fov = TUNING.BaseFov
local roll = 0 -- radians
local kick = 0 -- radians (pitch up)
local dipTarget = 0 -- studs (decays to 0)
local dip = 0 -- studs (follows dipTarget)
local applied = CFrame.identity -- offset currently baked into Camera.CFrame by the Post step
local pendingRot = CFrame.identity -- rotation for this frame (kick, roll), computed in Pre
local pendingDrop = 0 -- world studs down for this frame (landing dip), computed in Pre
local appliedThisFrame = false
local lastPreAt = os.clock()

local wallParams = RaycastParams.new()
wallParams.FilterType = Enum.RaycastFilterType.Exclude

local ceilingParams = RaycastParams.new()
ceilingParams.FilterType = Enum.RaycastFilterType.Exclude
ceilingParams.RespectCanCollide = true -- only things you could actually bump your head on

local function camera(): Camera?
	return Workspace.CurrentCamera
end

local function approach(current: number, target: number, dt: number, tau: number): number
	if tau <= 0 then
		return target
	end
	return target + (current - target) * math.exp(-dt / tau)
end

local function disconnectCharacter()
	for _, conn in charConns do
		conn:Disconnect()
	end
	table.clear(charConns)
end

local function resetEffects()
	roll = 0
	kick = 0
	dip = 0
	dipTarget = 0
	fov = TUNING.BaseFov
	pendingRot = CFrame.identity
	pendingDrop = 0
	dropAmount = 0
	ceilingLimit = TUNING.SlideMaxOffset
	naturalEye = nil
	local cam = camera()
	if cam then
		cam.CFrame = cam.CFrame * applied:Inverse()
		cam.FieldOfView = TUNING.BaseFov
	end
	applied = CFrame.identity
	local h = humanoid
	if h then
		h.CameraOffset = Vector3.zero
	end
end

local function applyFirstPerson()
	player.CameraMode = Enum.CameraMode.LockFirstPerson
	player.CameraMaxZoomDistance = 0.5
	player.CameraMinZoomDistance = 0.5
	local cam = camera()
	if cam then
		cam.CameraType = Enum.CameraType.Custom
	end
end

local function refreshFilters()
	local character = player.Character
	local list: { Instance } = if character then { character } else {}
	wallParams.FilterDescendantsInstances = list
	ceilingParams.FilterDescendantsInstances = list
end

-- Which side the wallrun wall is on: +1 right, -1 left, 0 none.
local function wallSide(r: BasePart): number
	local cam = camera()
	if not cam then
		return 0
	end
	local right = Vector3.new(cam.CFrame.RightVector.X, 0, cam.CFrame.RightVector.Z)
	if right.Magnitude < 1e-3 then
		return 0
	end
	right = right.Unit
	local origin = r.Position
	local dist = r.Size.X / 2 + TUNING.WallProbeDistance
	local function isWall(hit: RaycastResult?): boolean
		return hit ~= nil and CollectionService:HasTag(hit.Instance, TagsModule.Tags.WallRun)
	end
	local rightHit = Workspace:Raycast(origin, right * dist, wallParams)
	if isWall(rightHit) then
		return 1
	end
	local leftHit = Workspace:Raycast(origin, -right * dist, wallParams)
	if isWall(leftHit) then
		return -1
	end
	return 0
end

-- Lowest ceiling above the root (and slightly ahead of it), as the highest eye position allowed
-- relative to the root center. nil = nothing overhead.
local function ceilingAllowed(rp: BasePart): number?
	local up = Vector3.new(0, TUNING.CeilingProbeUp, 0)
	local origin = rp.Position
	local best: number? = nil
	local function probe(from: Vector3)
		local hit = Workspace:Spherecast(from, TUNING.CeilingProbeRadius, up, ceilingParams)
		if hit then
			local allowed = hit.Position.Y - TUNING.CeilingClearance - origin.Y
			if best == nil or allowed < (best :: number) then
				best = allowed
			end
		end
	end
	probe(origin)
	local v = rp.AssemblyLinearVelocity
	local ahead = Vector3.new(v.X, 0, v.Z) * TUNING.CeilingLookAhead
	local dist = math.min(ahead.Magnitude, TUNING.CeilingLookAheadMax)
	if dist > 0.5 then
		local dir = ahead.Unit
		-- Do not probe through a wall in front of us.
		local block = Workspace:Raycast(origin, dir * (dist + TUNING.CeilingProbeRadius), ceilingParams)
		if block then
			dist = math.max(0, block.Distance - TUNING.CeilingProbeRadius)
		end
		if dist > 0.5 then
			probe(origin + dir * dist)
		end
	end
	return best
end

-- Extra downward push (studs) so the eye at `pos` keeps CeilingClearance from anything overhead.
local function hardCeilingPush(pos: Vector3): number
	local rp = root
	if not alive or not rp or rp.Parent == nil then
		return 0
	end
	local height = pos.Y - rp.Position.Y
	if height <= TUNING.MinEyeAboveRoot then
		return 0
	end
	local start = Vector3.new(pos.X, rp.Position.Y, pos.Z)
	local hit = Workspace:Spherecast(
		start,
		TUNING.CeilingHardRadius,
		Vector3.new(0, height + TUNING.CeilingClearance, 0),
		ceilingParams
	)
	if not hit then
		return 0
	end
	local push = pos.Y + TUNING.CeilingClearance - hit.Position.Y
	return math.clamp(push, 0, height - TUNING.MinEyeAboveRoot)
end

-- The full offset for a camera CFrame produced by Roblox's camera this frame. Post and the
-- pre-Post getters use the same function, so a shot fired before Post sees what Post will render.
local function computeOffset(camCF: CFrame): CFrame
	local drop = pendingDrop
	drop += hardCeilingPush(camCF.Position - Vector3.new(0, drop, 0))
	if drop <= 1e-4 then
		return pendingRot
	end
	local localDrop: Vector3 = camCF:VectorToObjectSpace(Vector3.new(0, -drop, 0))
	return CFrame.new(localDrop) * pendingRot
end

local function preStep()
	local now = os.clock()
	local dt = math.clamp(now - lastPreAt, 0, 0.1)
	lastPreAt = now
	appliedThisFrame = false

	local cam = camera()
	if not cam then
		return
	end
	-- Remove last frame's offset so Roblox's camera works from the player's real look direction.
	if applied ~= CFrame.identity then
		cam.CFrame = cam.CFrame * applied:Inverse()
		applied = CFrame.identity
	end

	local r = root
	local h = humanoid
	local live = alive and r ~= nil and h ~= nil and r.Parent ~= nil
	if live then
		refreshFilters()
	end

	-- Kick recovery
	kick = approach(kick, 0, dt, TUNING.KickRecovery)

	-- Landing dip: the target jumps on landing and decays; the eye follows it quickly.
	dipTarget = approach(dipTarget, 0, dt, TUNING.LandRecovery)
	dip = approach(dip, dipTarget, dt, TUNING.LandAttack)

	-- Wallrun roll (away from the wall)
	local targetRoll = 0
	if
		live
		and TUNING.WallrunRollDeg ~= 0
		and rollScale > 0
		and MovementController
		and MovementController.State == "WallRun"
	then
		targetRoll = wallSide(r :: BasePart) * math.rad(TUNING.WallrunRollDeg) * rollScale
	end
	roll = approach(roll, targetRoll, dt, TUNING.RollSmoothing)

	-- Speed FOV
	local speed = 0
	if live and MovementController and type(MovementController.GetSpeed) == "function" then
		speed = MovementController.GetSpeed()
	end
	local span = math.max(1, TUNING.FovFullSpeed - TUNING.FovStartSpeed)
	local t = math.clamp((speed - TUNING.FovStartSpeed) / span, 0, 1)
	local targetFov = TUNING.BaseFov + TUNING.SpeedFovMax * (t * (2 - t)) -- ease-out
	fov = approach(fov, targetFov, dt, TUNING.FovSmoothing)

	-- Slide: when HipHeight drops, the root falls and the camera with it. Let the view follow that
	-- drop on an eased curve instead (never higher than before, never lagging a jump: only the part of
	-- the real drop that is ahead of the eased curve is held back). Standing up is left instant.
	if live then
		local hum = h :: Humanoid
		local rp = r :: BasePart
		local hip = hum.HipHeight
		if hip < lastHipHeight - 1e-3 then
			dropAmount = math.min(lastHipHeight - hip, TUNING.SlideMaxOffset)
			dropStartY = rp.Position.Y
			dropStartAt = now
		elseif hip > lastHipHeight + 1e-3 then
			dropAmount = 0
		end
		lastHipHeight = hip
		local offY = 0
		if dropAmount > 0 then
			local elapsed = now - dropStartAt
			if elapsed < TUNING.SlideSmoothWindow then
				local eased = dropAmount * (1 - math.exp(-elapsed / TUNING.SlideSmoothing))
				local realDrop = dropStartY - rp.Position.Y
				-- Cap by what is left of the eased curve so a fall off a ledge never snaps at the end.
				offY = math.clamp(realDrop - eased, 0, dropAmount - eased)
			else
				dropAmount = 0
			end
		end
		offY += TUNING.EyeHeightAdjust

		-- Ceiling: keep the eye under low geometry (slide beam). Eased, then hard-checked in Post.
		local limitTarget = TUNING.SlideMaxOffset
		local natural = naturalEye
		if natural then
			local allowed = ceilingAllowed(rp)
			if allowed then
				limitTarget = math.max(allowed, TUNING.MinEyeAboveRoot) - natural
			end
		end
		local tau = if limitTarget < ceilingLimit then TUNING.CeilingDownTau else TUNING.CeilingUpTau
		ceilingLimit = approach(ceilingLimit, limitTarget, dt, tau)
		offY = math.min(offY, ceilingLimit)

		hum.CameraOffset = rp.CFrame:VectorToObjectSpace(Vector3.new(0, offY, 0))
	end

	pendingDrop = if live then dip else 0
	pendingRot = CFrame.Angles(kick, 0, 0) * CFrame.Angles(0, 0, roll)
end

local function postStep()
	local cam = camera()
	if not cam then
		return
	end
	cam.FieldOfView = fov

	-- Measure Roblox's own eye height (without our CameraOffset) for next frame's ceiling limit.
	local rp = root
	local h = humanoid
	if alive and rp and h and rp.Parent then
		local offsetWorld = rp.CFrame:VectorToWorldSpace(h.CameraOffset)
		naturalEye = cam.CFrame.Position.Y - rp.Position.Y - offsetWorld.Y
		if not eyeChecked and RunService:IsStudio() then
			eyeChecked = true
			local character = rp.Parent
			local head = character and character:FindFirstChild("Head")
			if head and head:IsA("BasePart") then
				-- Studio-only, once per life: lets the lead confirm the eye sits at the (taller) head.
				print(
					string.format(
						"[Karton] Camera eye check: eye %.2f above root, %.2f above head center (head %.2f tall)",
						naturalEye :: number,
						cam.CFrame.Position.Y - offsetWorld.Y - head.Position.Y,
						head.Size.Y
					)
				)
			end
		end
	end

	local off = computeOffset(cam.CFrame)
	if off ~= CFrame.identity then
		cam.CFrame = cam.CFrame * off
	end
	applied = off
	appliedThisFrame = true

	if alive and UserInputService.MouseBehavior ~= Enum.MouseBehavior.LockCenter then
		if not UserInputService:GetFocusedTextBox() then
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		end
	end
end

local function onFired()
	if not alive then
		return
	end
	kick = math.min(kick + math.rad(TUNING.KickPitchDeg), math.rad(TUNING.KickMaxDeg))
end

local function onLanded(downSpeed: number?)
	if not alive or type(downSpeed) ~= "number" or TUNING.LandDipMax <= 0 then
		return
	end
	local span = math.max(1, TUNING.LandFullSpeed - TUNING.LandMinSpeed)
	local t = math.clamp((downSpeed - TUNING.LandMinSpeed) / span, 0, 1)
	if t > 0 then
		dipTarget = math.max(dipTarget, TUNING.LandDipMax * t)
	end
end

local function setupCharacter(character: Model)
	disconnectCharacter()
	alive = false
	humanoid = nil
	root = nil
	resetEffects()
	applyFirstPerson()

	local h = character:WaitForChild("Humanoid", 10)
	local r = character:WaitForChild("HumanoidRootPart", 10)
	if player.Character ~= character then
		return -- replaced while waiting
	end
	if not (h and h:IsA("Humanoid") and r and r:IsA("BasePart")) then
		warn("[Karton] CameraController: character has no Humanoid/HumanoidRootPart; plain first person only")
		return
	end
	humanoid = h
	root = r
	lastHipHeight = h.HipHeight
	h.CameraOffset = Vector3.zero
	eyeChecked = false
	alive = h.Health > 0
	local cam = camera()
	if cam then
		cam.CameraSubject = h
	end
	UserInputService.MouseIconEnabled = false

	table.insert(
		charConns,
		h.Died:Connect(function()
			alive = false
			resetEffects()
		end)
	)
end

local function frameOffset(camCF: CFrame): CFrame
	return if appliedThisFrame then CFrame.identity else computeOffset(camCF)
end

function CameraController.GetCameraCFrame(): CFrame
	local cam = camera()
	if not cam then
		return CFrame.identity
	end
	local cf = cam.CFrame
	return cf * frameOffset(cf)
end

function CameraController.GetAimRay(): Ray
	-- The look vector of a symmetric perspective camera passes through the exact viewport center,
	-- which is where HudController draws the reticle (IgnoreGuiInset = true). Translations (dip,
	-- ceiling push) and roll never change this vector; only the brief kick does, and it moves the
	-- rendered view by the same amount, so the reticle stays on the shot.
	local cf = CameraController.GetCameraCFrame()
	return Ray.new(cf.Position, cf.LookVector)
end

-- 0..1 multiplier on Tuning.WallrunRollDeg (for a future settings menu). 0 turns roll off.
function CameraController.SetRollScale(scale: number)
	if type(scale) ~= "number" or scale ~= scale then
		return
	end
	rollScale = math.clamp(scale, 0, 1)
end

function CameraController.GetRollScale(): number
	return rollScale
end

function CameraController.Init(registry: { [string]: any })
	MovementController = registry.MovementController
	WeaponController = registry.WeaponController
end

function CameraController.Start()
	applyFirstPerson()

	RunService:BindToRenderStep(PRE_STEP, Enum.RenderPriority.Camera.Value - 1, preStep)
	RunService:BindToRenderStep(POST_STEP, Enum.RenderPriority.Camera.Value + 1, postStep)

	if WeaponController and WeaponController.Fired then
		WeaponController.Fired:Connect(onFired)
	else
		warn("[Karton] CameraController: WeaponController.Fired missing; no shot kick")
	end
	if MovementController and MovementController.Landed then
		MovementController.Landed:Connect(onLanded)
	end -- else: no landing dip until MovementController.Landed exists (Build 02 movement)

	player.CharacterAdded:Connect(setupCharacter)
	player.CharacterRemoving:Connect(function(character: Model)
		local h = humanoid
		if h == nil or h:IsDescendantOf(character) then
			disconnectCharacter()
			alive = false
			resetEffects()
			humanoid = nil
			root = nil
		end
	end)
	if player.Character then
		task.spawn(setupCharacter, player.Character)
	end
end

return CameraController
