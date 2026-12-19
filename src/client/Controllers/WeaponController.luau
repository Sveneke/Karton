--!strict
--[[
	WeaponController (owner: karton-combat)

	Local weapon handling: predicted ammo, cadence and reload, FireWeapon / ReloadWeapon requests, local
	tracer + muzzle flash, and tracers for other players' shots. The server (WeaponService) decides hits,
	damage and eliminations and corrects ammo/reload with WeaponState.

	Aim: the center reticle. Uses registry.CameraController.GetAimRay() when available, else the camera
	CFrame. Input: InputController actions "Fire" (hold) and "Reload". Firing works in every movement state.

	The local tracer mirrors the server's cover checks (Head -> muzzle, Head -> aim point) so a camera
	peeking past a corner shows the tracer stopping on the cover, as the server will resolve it. Hit
	markers come only from the server (HitConfirmed, re-fired here as WeaponController.HitConfirmed).

	Public API (BUILD01_INTERFACES): WeaponId, Ammo, MagazineSize, Reloading, Fired, AmmoChanged.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Signal = require(Shared.Util.Signal)
local Types = require(Shared.Types)
local TagsModule = require(Shared.Tags)
local Weapons = require(Shared.Config.WeaponPacks)
local WeaponTuning = require(Shared.Config.WeaponTuning)

local Tags = TagsModule.Tags
local localPlayer = Players.LocalPlayer

-- TEMP: after pressing R, ignore a "not reloading" correction for this long (request still in flight).
local RELOAD_ACK_WINDOW = 0.75
-- At most this many shots per frame when the frame rate drops below the fire rate.
local MAX_SHOTS_PER_FRAME = 3

local WeaponController = {
	Priority = 30,
	WeaponId = "",
	Ammo = 0,
	MagazineSize = 0,
	Reloading = false,
	CombatEnabled = true,
	Fired = Signal.new() :: Signal.Signal<()>,
	AmmoChanged = Signal.new() :: Signal.Signal<()>,
	HitConfirmed = Signal.new() :: Signal.Signal<{ [string]: any }>, -- server-confirmed hit payload
}

local registry: { [string]: any } = {}
local InputController: any

local fireEvent: RemoteEvent
local reloadEvent: RemoteEvent

local alive = false
local nextShotAt = 0
local lastSentShotId = 0
local reloadEndsAt = 0
local reloadRequestedAt = -math.huge
local fxFolder: Folder? = nil

--------------------------------------------------------------------------------------------------
-- Helpers

local function currentDef(): Types.WeaponDef?
	return Weapons[WeaponController.WeaponId]
end

local function getHumanoid(): Humanoid?
	local character = localPlayer.Character
	return if character then character:FindFirstChildOfClass("Humanoid") else nil
end

local function isAlive(): boolean
	local humanoid = getHumanoid()
	return alive and humanoid ~= nil and humanoid.Health > 0
end

local function getAimRay(): (Vector3, Vector3)
	local camController = registry.CameraController
	if camController and type(camController.GetAimRay) == "function" then
		local ok, ray = pcall(camController.GetAimRay)
		if ok and typeof(ray) == "Ray" and ray.Direction.Magnitude > 1e-3 then
			return ray.Origin, ray.Direction.Unit
		end
	end
	local cf = (workspace.CurrentCamera :: Camera).CFrame
	return cf.Position, cf.LookVector
end

local function getMuzzleStart(origin: Vector3, direction: Vector3, tuning: WeaponTuning.Tuning): Vector3
	local viewmodel = registry.ViewmodelController
	if viewmodel and type(viewmodel.GetMuzzleWorldPosition) == "function" then
		local ok, pos = pcall(viewmodel.GetMuzzleWorldPosition)
		if ok and typeof(pos) == "Vector3" then
			return pos
		end
	end
	local frame = CFrame.lookAt(origin, origin + direction)
	local off = tuning.CameraMuzzleOffset
	return origin + frame.RightVector * off.X - frame.UpVector * off.Y + frame.LookVector * off.Z
end

local function getFxFolder(): Folder
	if fxFolder and fxFolder.Parent then
		return fxFolder
	end
	local folder = Instance.new("Folder")
	folder.Name = "KartonLocalWeaponFX"
	folder.Parent = workspace
	fxFolder = folder
	return folder
end

local function cosmeticPart(color: Color3, size: Vector3, cframe: CFrame, shape: Enum.PartType?): Part
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.CastShadow = false
	part.Material = Enum.Material.Neon
	part.Color = color
	part.Shape = shape or Enum.PartType.Block
	part.Size = size
	part.CFrame = cframe
	CollectionService:AddTag(part, Tags.Cosmetic)
	part.Parent = getFxFolder()
	return part
end

local function fadeAndDestroy(part: BasePart, lifetime: number)
	local tween =
		TweenService:Create(part, TweenInfo.new(lifetime, Enum.EasingStyle.Linear), { Transparency = 1 })
	tween:Play()
	task.delay(lifetime + 0.02, function()
		part:Destroy()
	end)
end

local function drawTracer(from: Vector3, to: Vector3, tuning: WeaponTuning.Tuning)
	local delta = to - from
	local length = delta.Magnitude
	if length < 0.05 then
		return
	end
	local w = tuning.TracerWidth
	local tracer =
		cosmeticPart(tuning.TracerColor, Vector3.new(w, w, length), CFrame.lookAt(from + delta * 0.5, to))
	fadeAndDestroy(tracer, tuning.TracerLifetime)
	local spark =
		cosmeticPart(tuning.TracerColor, Vector3.new(0.3, 0.3, 0.3), CFrame.new(to), Enum.PartType.Ball)
	fadeAndDestroy(spark, tuning.TracerLifetime * 1.5)
end

local function drawFlash(at: Vector3, tuning: WeaponTuning.Tuning)
	local flash =
		cosmeticPart(tuning.FlashColor, Vector3.new(0.45, 0.45, 0.45), CFrame.new(at), Enum.PartType.Ball)
	local light = Instance.new("PointLight")
	light.Color = tuning.FlashColor
	light.Range = 8
	light.Brightness = 3
	light.Parent = flash
	task.delay(tuning.FlashLifetime, function()
		flash:Destroy()
	end)
end

local function raycast(origin: Vector3, vector: Vector3, ignore: { Instance }): RaycastResult?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	params.IgnoreWater = true
	for _ = 1, 4 do
		local result = workspace:Raycast(origin, vector, params)
		if not result then
			return nil
		end
		if not CollectionService:HasTag(result.Instance, Tags.Cosmetic) then
			return result
		end
		table.insert(ignore, result.Instance)
		params.FilterDescendantsInstances = ignore
	end
	return nil
end

-- Mirror of the server hitscan resolution, for the tracer end point only (no damage here).
local function predictImpact(
	origin: Vector3,
	direction: Vector3,
	range: number,
	tuning: WeaponTuning.Tuning
): Vector3
	local character = localPlayer.Character
	local ignore: { Instance } = { getFxFolder() }
	if character then
		table.insert(ignore, character)
	end
	local head = character and character:FindFirstChild("Head")
	if head and head:IsA("BasePart") then
		local firePos = head.Position
		local frame = CFrame.lookAt(firePos, firePos + direction)
		local off = tuning.ServerMuzzleOffset
		local muzzle = firePos + frame.RightVector * off.X - frame.UpVector * off.Y + frame.LookVector * off.Z
		local muzzleHit = raycast(firePos, muzzle - firePos, table.clone(ignore))
		if muzzleHit then
			return muzzleHit.Position
		end
		local camHit = raycast(origin, direction * range, table.clone(ignore))
		local aimPoint = if camHit then camHit.Position else origin + direction * range
		local toAim = aimPoint - firePos
		local dist = toAim.Magnitude
		if dist > 1e-3 then
			local eps = WeaponTuning.CoverEpsilon
			local headHit = raycast(firePos, toAim.Unit * (dist + eps), table.clone(ignore))
			if headHit and (headHit.Position - firePos).Magnitude < dist - eps then
				return headHit.Position
			end
		end
		return aimPoint
	end
	local camHit = raycast(origin, direction * range, ignore)
	return if camHit then camHit.Position else origin + direction * range
end

--------------------------------------------------------------------------------------------------
-- Reload

local function cancelReload()
	if WeaponController.Reloading then
		WeaponController.Reloading = false
		WeaponController.AmmoChanged:Fire()
	end
end

local function requestReload()
	local def = currentDef()
	if not def or not isAlive() or WeaponController.Reloading then
		return
	end
	if WeaponController.Ammo >= WeaponController.MagazineSize then
		return
	end
	local now = os.clock()
	WeaponController.Reloading = true
	reloadEndsAt = now + def.ReloadTime
	reloadRequestedAt = now
	reloadEvent:FireServer(WeaponController.WeaponId)
	WeaponController.AmmoChanged:Fire()
end

--------------------------------------------------------------------------------------------------
-- Fire models (client side). Keyed by WeaponTuning FireModel; only Hitscan exists in Build 01.

local FireModels: { [string]: (def: Types.WeaponDef, tuning: WeaponTuning.Tuning) -> () } = {}

FireModels.Hitscan = function(def: Types.WeaponDef, tuning: WeaponTuning.Tuning)
	local origin, direction = getAimRay()
	lastSentShotId += 1
	WeaponController.Ammo -= 1
	fireEvent:FireServer(WeaponController.WeaponId, origin, direction, lastSentShotId)

	local muzzle = getMuzzleStart(origin, direction, tuning)
	local impact = predictImpact(origin, direction, def.Range, tuning)
	drawFlash(muzzle, tuning)
	drawTracer(muzzle, impact, tuning)

	WeaponController.Fired:Fire()
	WeaponController.AmmoChanged:Fire()
end

-- One trigger attempt. Returns true if a shot went out.
local function tryFire(now: number): boolean
	local def = currentDef()
	if not def or not isAlive() or not WeaponController.CombatEnabled or WeaponController.Reloading then
		return false
	end
	if WeaponController.Ammo <= 0 then
		requestReload() -- auto-reload on an empty trigger pull
		return false
	end
	if now < nextShotAt then
		return false
	end
	local tuning = WeaponTuning.For(def.Id)
	local handler = FireModels[tuning.FireModel]
	if not handler then
		return false
	end
	local interval = 1 / def.FireRate
	-- Keep cadence exact while holding, but never bank shots while the trigger was idle.
	nextShotAt = if now - nextShotAt > interval then now + interval else nextShotAt + interval
	handler(def, tuning)
	return true
end

local function onRenderStep()
	local now = os.clock()
	if WeaponController.Reloading and now >= reloadEndsAt then
		WeaponController.Reloading = false
		WeaponController.Ammo = WeaponController.MagazineSize
		WeaponController.AmmoChanged:Fire()
	end
	local def = currentDef()
	if def and def.FireMode == "Auto" and InputController and InputController.IsDown("Fire") then
		for _ = 1, MAX_SHOTS_PER_FRAME do
			if not tryFire(now) or now < nextShotAt then
				break
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Server corrections and replication

local function onWeaponState(payload: unknown)
	if type(payload) ~= "table" then
		return
	end
	local data = payload :: { [string]: any }
	local weaponId = if type(data.WeaponId) == "string" then data.WeaponId else ""
	local serverAmmo = if type(data.Ammo) == "number" then data.Ammo else 0
	local lastShotId = if type(data.LastShotId) == "number" then data.LastShotId else lastSentShotId
	local pending = math.max(0, lastSentShotId - lastShotId) -- shots the server has not processed yet

	WeaponController.WeaponId = weaponId
	WeaponController.MagazineSize = if type(data.MagazineSize) == "number" then data.MagazineSize else 0
	WeaponController.Ammo = math.max(0, serverAmmo - pending)
	WeaponController.CombatEnabled = data.CombatEnabled ~= false

	local now = os.clock()
	if data.Reloading == true then
		WeaponController.Reloading = true
		local remaining = if type(data.ReloadRemaining) == "number" then data.ReloadRemaining else 0
		reloadEndsAt = now + remaining
	elseif WeaponController.Reloading and now - reloadRequestedAt < RELOAD_ACK_WINDOW then
		-- Our reload request is still in flight; keep the local reload running.
	else
		WeaponController.Reloading = false
	end
	WeaponController.AmmoChanged:Fire()
end

local function onShotReplicate(shooter: unknown, origin: unknown, hitPoint: unknown)
	if shooter == localPlayer or typeof(origin) ~= "Vector3" or typeof(hitPoint) ~= "Vector3" then
		return
	end
	-- ShotReplicate carries no weapon id yet (proposal to lead); Build 01 only has the rifle.
	local tuning = WeaponTuning.For("Rifle")
	drawFlash(origin, tuning)
	drawTracer(origin, hitPoint, tuning)
end

--------------------------------------------------------------------------------------------------
-- Character lifecycle

local function onCharacterAdded(character: Model)
	alive = true
	nextShotAt = 0
	cancelReload()
	local humanoid = character:WaitForChild("Humanoid", 10)
	if humanoid and humanoid:IsA("Humanoid") then
		humanoid.Died:Once(function()
			if localPlayer.Character == character then
				alive = false
				cancelReload() -- the server clears state too; the next Equip refills
			end
		end)
	end
end

function WeaponController.Init(reg: { [string]: any })
	registry = reg
	InputController = reg.InputController
end

function WeaponController.Start()
	fireEvent = Net.Event("FireWeapon")
	reloadEvent = Net.Event("ReloadWeapon")

	Net.Event("WeaponState").OnClientEvent:Connect(onWeaponState)
	Net.Event("ShotReplicate").OnClientEvent:Connect(onShotReplicate)
	Net.Event("HitConfirmed").OnClientEvent:Connect(function(payload: unknown)
		if type(payload) == "table" then
			WeaponController.HitConfirmed:Fire(payload :: { [string]: any })
		end
	end)

	if InputController then
		InputController.ActionBegan:Connect(function(action: string)
			if action == "Reload" then
				requestReload()
			elseif action == "Fire" then
				local def = currentDef()
				if def and WeaponController.Ammo <= 0 and not WeaponController.Reloading then
					requestReload()
				elseif def and def.FireMode ~= "Auto" then
					tryFire(os.clock())
				end
			end
		end)
	else
		warn("[Karton] WeaponController: InputController missing, weapon input disabled")
	end

	localPlayer.CharacterAdded:Connect(onCharacterAdded)
	if localPlayer.Character then
		task.spawn(onCharacterAdded, localPlayer.Character)
	end

	-- After the camera so the aim ray matches the frame the player sees.
	RunService:BindToRenderStep("KartonWeapon", Enum.RenderPriority.Camera.Value + 1, onRenderStep)
end

return WeaponController
