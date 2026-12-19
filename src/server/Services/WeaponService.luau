--!strict
--[[
	WeaponService (owner: karton-combat)

	Server authority for shots, damage and eliminations. Clients only ask: FireWeapon(weaponId, origin,
	direction, shotId) where origin is the camera position and direction the reticle ray. The server
	checks the equipped weapon, a living shooter, combat enabled (match phase / Sin pause), cadence, ammo,
	reload, origin plausibility and range, then resolves the hit itself:

	  1. Ray from the claimed camera origin along the direction finds the aim point.
	  2. Ray from the Head (the real firing position) to that aim point. Anything clearly in front of the
	     aim point is what actually gets hit, so a camera peeking past a corner cannot shoot through cover.
	  3. The Head -> muzzle segment must be clear too, otherwise the shot hits that obstruction.

	Players and registered targets (practice target) share one damage and elimination path.
	Eliminated fires exactly once per victim LifeId (EliminationLedger). This service never awards money:
	karton-match listens to Eliminated.

	No lag compensation in Build 01: hits resolve against current server positions. The practice target
	is static, so hits on it are exact; moving players may need leading at high ping.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Signal = require(Shared.Util.Signal)
local Types = require(Shared.Types)
local TagsModule = require(Shared.Tags)
local Weapons = require(Shared.Config.WeaponPacks)
local WeaponTuning = require(Shared.Config.WeaponTuning)
local EliminationLedger = require(Shared.Rules.EliminationLedger)
local LifeIds = require(script.Parent.Parent.Lib.LifeIds)

local Tags = TagsModule.Tags
local Attributes = TagsModule.Attributes

-- Build 01 fallback: until MatchService calls Equip on spawn, equip this on CharacterAdded.
local FALLBACK_WEAPON = "Rifle"
local FALLBACK_AUTO_EQUIP = true

type WeaponState = {
	weaponId: string,
	ammo: number,
	reloadingUntil: number?, -- os.clock() when the reload completes, nil when not reloading
	reloadToken: number,
	tokens: number, -- cadence token bucket
	tokensAt: number,
}

type HitResult = {
	instance: BasePart?,
	position: Vector3,
	distance: number, -- from the firing position (Head)
}

type Victim = {
	model: Model,
	humanoid: Humanoid,
	player: Player?,
	isPractice: boolean,
}

local WeaponService = {
	Priority = 20,
	Eliminated = Signal.new() :: Signal.Signal<Types.EliminationRecord>,
}

local registry: { [string]: any } = {}
local states: { [Player]: WeaponState } = {}
local lastShotIds: { [Player]: number } = {} -- survives death so client ammo reconciliation stays right
local targets: { [Model]: boolean } = {} -- registered non-player damageables -> isPractice
local ledger = EliminationLedger.new()
local combatEnabled = true
local warnedMissingLifeId = false

local fireEvent: RemoteEvent
local stateEvent: RemoteEvent
local hitEvent: RemoteEvent
local replicateEvent: RemoteEvent

--------------------------------------------------------------------------------------------------
-- State and corrections

local function sendState(player: Player)
	local state = states[player]
	local def = if state then Weapons[state.weaponId] else nil
	local remaining = 0
	if state and state.reloadingUntil then
		remaining = math.max(0, state.reloadingUntil - os.clock())
	end
	local character = player.Character
	if character then
		character:SetAttribute(Attributes.Reloading, state ~= nil and state.reloadingUntil ~= nil)
	end
	stateEvent:FireClient(player, {
		WeaponId = if state then state.weaponId else "",
		Ammo = if state then state.ammo else 0,
		MagazineSize = if def then def.MagazineSize else 0,
		Reloading = state ~= nil and state.reloadingUntil ~= nil,
		-- Additive fields (proposal to lead for the Net.luau comment):
		ReloadRemaining = remaining,
		LastShotId = lastShotIds[player] or 0,
		CombatEnabled = combatEnabled,
	})
end

local function finishReload(state: WeaponState)
	local def = Weapons[state.weaponId]
	state.reloadingUntil = nil
	state.reloadToken += 1
	state.ammo = def.MagazineSize
end

local function startReload(player: Player, state: WeaponState): boolean
	local def = Weapons[state.weaponId]
	if state.reloadingUntil or state.ammo >= def.MagazineSize then
		return false
	end
	state.reloadToken += 1
	local token = state.reloadToken
	state.reloadingUntil = os.clock() + def.ReloadTime
	task.delay(def.ReloadTime, function()
		if states[player] == state and state.reloadToken == token and state.reloadingUntil then
			finishReload(state)
			sendState(player)
		end
	end)
	return true
end

function WeaponService.Equip(player: Player, weaponId: string)
	local def = Weapons[weaponId]
	if not def then
		warn(`[Karton] WeaponService.Equip: unknown weapon {weaponId}`)
		return
	end
	local old = states[player]
	states[player] = {
		weaponId = weaponId,
		ammo = def.MagazineSize,
		reloadingUntil = nil,
		reloadToken = if old then old.reloadToken + 1 else 0,
		tokens = WeaponTuning.For(weaponId).CadenceBurst,
		tokensAt = os.clock(),
	}
	sendState(player)
end

function WeaponService.SetCombatEnabled(enabled: boolean)
	if combatEnabled == enabled then
		return
	end
	combatEnabled = enabled
	for player in states do
		sendState(player)
	end
end

function WeaponService.IsCombatEnabled(): boolean
	return combatEnabled
end

function WeaponService.RegisterTarget(model: Model, isPractice: boolean)
	targets[model] = isPractice
	model.Destroying:Once(function()
		targets[model] = nil
	end)
end

-- Round reset: clear the per-life ledger (LifeIds stay unique, this only bounds memory).
function WeaponService.ResetLedger()
	EliminationLedger.Reset(ledger)
end

function WeaponService.GetState(player: Player): (string?, number?, boolean)
	local state = states[player]
	if not state then
		return nil, nil, false
	end
	return state.weaponId, state.ammo, state.reloadingUntil ~= nil
end

--------------------------------------------------------------------------------------------------
-- Targets

local function isFiniteNumber(n: number): boolean
	return n == n and math.abs(n) < 1e6
end

local function isFiniteVector(v: Vector3): boolean
	return isFiniteNumber(v.X) and isFiniteNumber(v.Y) and isFiniteNumber(v.Z)
end

-- Nearest ancestor Model with a living or dead Humanoid that is a player character or a target.
local function findVictim(part: Instance): Victim?
	local node: Instance? = part.Parent
	while node and node ~= workspace do
		if node:IsA("Model") then
			local humanoid = node:FindFirstChildOfClass("Humanoid")
			if humanoid then
				local player = Players:GetPlayerFromCharacter(node)
				if player then
					return { model = node, humanoid = humanoid, player = player, isPractice = false }
				end
				local registered = targets[node]
				if registered ~= nil then
					return { model = node, humanoid = humanoid, player = nil, isPractice = registered }
				end
				if CollectionService:HasTag(node, Tags.PracticeTarget) then
					return { model = node, humanoid = humanoid, player = nil, isPractice = true }
				end
				return nil -- an unregistered humanoid: not a valid target
			end
		end
		node = node.Parent
	end
	return nil
end

-- The one hostility rule. Build 01 is FFA: every other player is hostile unless both share a Team.
function WeaponService.CanDamage(shooter: Player, victim: Model): boolean
	local victimPlayer = Players:GetPlayerFromCharacter(victim)
	if victimPlayer then
		if victimPlayer == shooter then
			return false
		end
		if
			shooter.Team ~= nil
			and victimPlayer.Team ~= nil
			and shooter.Team == victimPlayer.Team
			and not shooter.Neutral
		then
			return false
		end
		return true
	end
	return targets[victim] ~= nil or CollectionService:HasTag(victim, Tags.PracticeTarget)
end

--------------------------------------------------------------------------------------------------
-- Raycasting

local function raycast(origin: Vector3, vector: Vector3, ignore: { Instance }): RaycastResult?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	params.IgnoreWater = true
	-- Non-CanQuery parts are skipped by the engine. Cosmetic parts should be non-CanQuery; skip any
	-- that are not, a few times at most.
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

-- Steps 1-3 from the header. Returns what the shot really hits, measured from the Head.
local function resolveHitscan(
	character: Model,
	head: BasePart,
	origin: Vector3,
	direction: Vector3,
	range: number,
	tuning: WeaponTuning.Tuning
): HitResult
	local firePos = head.Position

	-- (3) Head -> muzzle must be clear (rifle pushed into a wall hits the wall).
	local aimFrame = CFrame.lookAt(firePos, firePos + direction)
	local off = tuning.ServerMuzzleOffset
	local muzzle = firePos
		+ aimFrame.RightVector * off.X
		- aimFrame.UpVector * off.Y
		+ aimFrame.LookVector * off.Z
	local muzzleHit = raycast(firePos, muzzle - firePos, { character })
	if muzzleHit then
		return {
			instance = muzzleHit.Instance :: BasePart,
			position = muzzleHit.Position,
			distance = (muzzleHit.Position - firePos).Magnitude,
		}
	end

	-- (1) Camera ray finds the aim point.
	local camHit = raycast(origin, direction * range, { character })
	local aimPoint = if camHit then camHit.Position else origin + direction * range

	-- (2) Head -> aim point: anything clearly in front of the aim point is the real hit.
	local toAim = aimPoint - firePos
	local aimDist = toAim.Magnitude
	if aimDist > 1e-3 then
		local eps = WeaponTuning.CoverEpsilon
		local headHit = raycast(firePos, toAim.Unit * (aimDist + eps), { character })
		if headHit and (headHit.Position - firePos).Magnitude < aimDist - eps then
			return {
				instance = headHit.Instance :: BasePart,
				position = headHit.Position,
				distance = (headHit.Position - firePos).Magnitude,
			}
		end
	end

	return {
		instance = if camHit then camHit.Instance :: BasePart else nil,
		position = aimPoint,
		distance = aimDist,
	}
end

--------------------------------------------------------------------------------------------------
-- Damage and elimination (shared by players and the practice target)

local function applyHit(shooter: Player, weaponId: string, def: Types.WeaponDef, hit: HitResult)
	local part = hit.instance
	if not part then
		return
	end

	local victim = findVictim(part)
	if victim then
		if not WeaponService.CanDamage(shooter, victim.model) then
			return
		end
		local humanoid = victim.humanoid
		-- Dead victims take no more damage (late shots, two lethal shots in the same frame).
		if humanoid.Health <= 0 or humanoid:GetState() == Enum.HumanoidStateType.Dead then
			return
		end
		if victim.model:FindFirstChildOfClass("ForceField") then
			return -- spawn protection
		end
		local headshot = part.Name == "Head"
		local damage = def.Damage * (if headshot then def.HeadshotMultiplier else 1)
		local newHealth = math.max(0, humanoid.Health - damage)
		humanoid.Health = newHealth

		local kill = false
		if newHealth <= 0 then
			local lifeId = LifeIds.Get(victim.model)
			if lifeId == nil then
				-- Build 01 fallback: the spawner should LifeIds.Assign every damageable life.
				if not warnedMissingLifeId then
					warnedMissingLifeId = true
					warn(`[Karton] WeaponService: {victim.model.Name} has no LifeId; assigning one at death`)
				end
				lifeId = LifeIds.Assign(victim.model)
			end
			if EliminationLedger.Claim(ledger, lifeId :: number) then
				kill = true
				local record: Types.EliminationRecord = {
					Killer = shooter,
					Victim = victim.model,
					VictimPlayer = victim.player,
					LifeId = lifeId :: number,
					WeaponId = weaponId,
					Headshot = headshot,
					Distance = hit.distance,
					Time = workspace:GetServerTimeNow(),
					IsPractice = victim.isPractice,
				}
				WeaponService.Eliminated:Fire(record)
			end
		end

		hitEvent:FireClient(shooter, {
			Damage = damage,
			Headshot = headshot,
			Kill = kill,
			Target = if victim.player then "Player" else "Practice",
		})
		return
	end

	if CollectionService:HasTag(part, Tags.Destructible) then
		local destruction = registry.DestructionService
		if destruction and type(destruction.ApplyDamage) == "function" then
			destruction.ApplyDamage(part, def.Damage, shooter)
			hitEvent:FireClient(
				shooter,
				{ Damage = def.Damage, Headshot = false, Kill = false, Target = "Destructible" }
			)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Fire models. Each returns nothing; it consumes the validated shot. Add new models here
-- (projectile, beam, charge...) keyed by WeaponTuning FireModel.

type ShotContext = {
	player: Player,
	character: Model,
	head: BasePart,
	weaponId: string,
	def: Types.WeaponDef,
	tuning: WeaponTuning.Tuning,
	origin: Vector3,
	direction: Vector3,
}

local FireModels: { [string]: (ctx: ShotContext) -> () } = {}

FireModels.Hitscan = function(ctx: ShotContext)
	local hit = resolveHitscan(ctx.character, ctx.head, ctx.origin, ctx.direction, ctx.def.Range, ctx.tuning)
	applyHit(ctx.player, ctx.weaponId, ctx.def, hit)

	-- Other clients draw the tracer from roughly the third-person muzzle.
	local firePos = ctx.head.Position
	local aimFrame = CFrame.lookAt(firePos, firePos + ctx.direction)
	local off = ctx.tuning.ServerMuzzleOffset
	local muzzle = firePos
		+ aimFrame.RightVector * off.X
		- aimFrame.UpVector * off.Y
		+ aimFrame.LookVector * off.Z
	for _, other in Players:GetPlayers() do
		if other ~= ctx.player then
			replicateEvent:FireClient(other, ctx.player, muzzle, hit.position)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Request handling

local function reject(player: Player, _reason: string)
	-- print(`[Karton] shot rejected for {player.Name}: {_reason}`) -- Studio debugging
	sendState(player)
end

local function onFire(player: Player, weaponId: unknown, origin: unknown, direction: unknown, shotId: unknown)
	if typeof(weaponId) ~= "string" or typeof(origin) ~= "Vector3" or typeof(direction) ~= "Vector3" then
		return reject(player, "types")
	end
	if typeof(shotId) ~= "number" or shotId ~= shotId then
		return reject(player, "shotId")
	end
	if shotId <= (lastShotIds[player] or 0) then
		return -- replayed or reordered packet: ignore silently
	end
	lastShotIds[player] = shotId
	local state = states[player]
	if not state then
		return reject(player, "not equipped")
	end

	if not isFiniteVector(origin) or not isFiniteVector(direction) then
		return reject(player, "non-finite")
	end
	local mag = direction.Magnitude
	if math.abs(mag - 1) > WeaponTuning.DirectionTolerance then
		return reject(player, "direction")
	end
	local dir = direction / mag

	if weaponId ~= state.weaponId then
		return reject(player, "weapon mismatch")
	end
	local def = Weapons[weaponId]
	local tuning = WeaponTuning.For(weaponId)
	local handler = FireModels[tuning.FireModel]
	if not def or not handler then
		return reject(player, "no fire model")
	end

	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local head = character and character:FindFirstChild("Head")
	if
		not character
		or not humanoid
		or humanoid.Health <= 0
		or not root
		or not root:IsA("BasePart")
		or not head
		or not head:IsA("BasePart")
	then
		return reject(player, "dead")
	end

	if not combatEnabled then
		return reject(player, "combat disabled")
	end

	local now = os.clock()

	-- Reload: allow a short grace for latency, otherwise reject.
	if state.reloadingUntil then
		if now >= state.reloadingUntil - WeaponTuning.ReloadGrace then
			finishReload(state)
			sendState(player) -- also clears the replicated Reloading attribute
		else
			return reject(player, "reloading")
		end
	end

	if state.ammo <= 0 then
		startReload(player, state) -- empty trigger pull also reloads on the server
		return reject(player, "empty")
	end

	-- Cadence: token bucket with a small burst for network jitter.
	local rate = def.FireRate * tuning.CadenceSlack
	state.tokens = math.min(tuning.CadenceBurst, state.tokens + (now - state.tokensAt) * rate)
	state.tokensAt = now
	if state.tokens < 1 then
		return reject(player, "cadence")
	end

	-- Plausible origin: the camera must be near the Head (first person). TEMP tolerance.
	local speed = root.AssemblyLinearVelocity.Magnitude
	local tolerance = WeaponTuning.OriginToleranceBase + speed * WeaponTuning.OriginTolerancePerSpeed
	if (origin - head.Position).Magnitude > tolerance then
		return reject(player, "origin")
	end

	state.tokens -= 1
	state.ammo -= 1

	handler({
		player = player,
		character = character,
		head = head,
		weaponId = weaponId,
		def = def,
		tuning = tuning,
		origin = origin,
		direction = dir,
	})

	if state.ammo <= 0 then
		sendState(player) -- tell the client the magazine is empty (it will request a reload)
	end
end

local function onReload(player: Player, weaponId: unknown)
	local state = states[player]
	if not state or weaponId ~= state.weaponId then
		return sendState(player)
	end
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return sendState(player)
	end
	startReload(player, state)
	sendState(player)
end

local function onCharacterAdded(player: Player, character: Model)
	local humanoid = character:WaitForChild("Humanoid", 10)
	if humanoid and humanoid:IsA("Humanoid") then
		humanoid.Died:Once(function()
			if player.Character == character then
				states[player] = nil -- cancels any reload (token check), rejects late shots
			end
		end)
	end
	if FALLBACK_AUTO_EQUIP then
		-- Build 01 fallback: equip the rifle if match did not equip anything for this life.
		task.defer(function()
			if player.Character == character and states[player] == nil then
				WeaponService.Equip(player, FALLBACK_WEAPON)
			end
		end)
	end
end

local function onPlayerAdded(player: Player)
	player.CharacterAdded:Connect(function(character)
		onCharacterAdded(player, character)
	end)
	if player.Character then
		task.spawn(onCharacterAdded, player, player.Character)
	end
end

function WeaponService.Init(reg: { [string]: any })
	registry = reg
	-- Remotes exist already (Net.Setup runs before the Loader); grab them here so Equip works even if
	-- another service calls it before Start runs.
	fireEvent = Net.Event("FireWeapon")
	stateEvent = Net.Event("WeaponState")
	hitEvent = Net.Event("HitConfirmed")
	replicateEvent = Net.Event("ShotReplicate")
end

function WeaponService.Start()
	fireEvent.OnServerEvent:Connect(onFire)
	Net.Event("ReloadWeapon").OnServerEvent:Connect(onReload)

	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, player in Players:GetPlayers() do
		onPlayerAdded(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		states[player] = nil
		lastShotIds[player] = nil
	end)
end

return WeaponService
