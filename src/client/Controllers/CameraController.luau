--!strict
--[[
	CameraController (owner: karton-presentation)

	The one owner of camera updates in Build 01: first person, FOV, wallrun roll, shot kick and the
	slide height smoothing. Everything else reads the camera; nothing else writes it.

	Public API (BUILD01_INTERFACES):
	  CameraController.GetAimRay(): Ray        -- unit-direction ray through the exact viewport center
	  CameraController.GetCameraCFrame(): CFrame -- the CFrame rendered this frame (kick + roll included)

	How the effects stay off the aim point:
	  - Two render steps, bound once in Start and never rebound:
	      "KartonCameraPre"  at Camera - 1: removes last frame's roll/kick from Camera.CFrame and sets
	                                        Humanoid.CameraOffset (slide smoothing) before Roblox's camera runs.
	      "KartonCameraPost" at Camera + 1: applies this frame's roll/kick and FOV after Roblox's camera.
	    Roblox's camera therefore never sees our offsets, so the kick cannot accumulate into the
	    player's look direction: when it recovers, the aim is exactly where the mouse put it.
	  - Roll and FOV never move the center ray. The kick moves it briefly (a few tenths of a degree)
	    and the reticle sits at the viewport center, so reticle and shot always agree.
	  - GetAimRay/GetCameraCFrame include this frame's offsets even when called before the Post step
	    (WeaponController and the viewmodel also bind at Camera + 1).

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

-- TEMP camera feel values (Build 01). Provisional, tune after playtesting. Set any *Deg to 0 to disable.
local TUNING = {
	BaseFov = 80, -- TEMP
	SpeedFovMax = 12, -- TEMP extra degrees at FovFullSpeed
	FovStartSpeed = Movement.WalkSpeed, -- no kick at walking speed
	FovFullSpeed = 90, -- TEMP studs/s where the kick is full (grapple pull speed)
	FovSmoothing = 0.18, -- TEMP seconds (time constant)
	WallrunRollDeg = 5, -- TEMP modest; 0 disables roll
	RollSmoothing = 0.12, -- TEMP seconds
	WallProbeDistance = Movement.Wallrun.DetectDistance + 2.5,
	KickPitchDeg = 0.35, -- TEMP per shot
	KickMaxDeg = 1.5, -- TEMP cap while spraying
	KickRecovery = 0.08, -- TEMP seconds (time constant back to zero)
	SlideSmoothing = 0.07, -- TEMP seconds (time constant) of the eased slide drop
	SlideSmoothWindow = 0.35, -- seconds after a HipHeight drop during which the view is eased
	SlideMaxOffset = 3, -- studs, safety clamp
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

-- Effect state
local fov = TUNING.BaseFov
local roll = 0 -- radians
local kick = 0 -- radians (pitch up)
local applied = CFrame.identity -- offset currently baked into Camera.CFrame by the Post step
local pending = CFrame.identity -- offset for this frame, computed in Pre
local appliedThisFrame = false
local lastPreAt = os.clock()

local wallParams = RaycastParams.new()
wallParams.FilterType = Enum.RaycastFilterType.Exclude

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
	fov = TUNING.BaseFov
	pending = CFrame.identity
	dropAmount = 0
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
	local character = player.Character
	wallParams.FilterDescendantsInstances = if character then { character } else {}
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

	-- Kick recovery
	kick = approach(kick, 0, dt, TUNING.KickRecovery)

	-- Wallrun roll (away from the wall)
	local targetRoll = 0
	if
		live
		and TUNING.WallrunRollDeg ~= 0
		and MovementController
		and MovementController.State == "WallRun"
	then
		targetRoll = wallSide(r :: BasePart) * math.rad(TUNING.WallrunRollDeg)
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
		hum.CameraOffset = rp.CFrame:VectorToObjectSpace(Vector3.new(0, offY, 0))
	end

	pending = CFrame.Angles(kick, 0, 0) * CFrame.Angles(0, 0, roll)
end

local function postStep()
	local cam = camera()
	if not cam then
		return
	end
	cam.FieldOfView = fov
	if pending ~= CFrame.identity then
		cam.CFrame = cam.CFrame * pending
		applied = pending
	end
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

local function frameOffset(): CFrame
	return if appliedThisFrame then CFrame.identity else pending
end

function CameraController.GetCameraCFrame(): CFrame
	local cam = camera()
	if not cam then
		return CFrame.identity
	end
	return cam.CFrame * frameOffset()
end

function CameraController.GetAimRay(): Ray
	-- The look vector of a symmetric perspective camera passes through the exact viewport center,
	-- which is where HudController draws the reticle (IgnoreGuiInset = true).
	local cf = CameraController.GetCameraCFrame()
	return Ray.new(cf.Position, cf.LookVector)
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
