--!strict
--[[
	MovementService (owner: karton-movement)

	Server side of traversal. Movement physics run on the owning client (MovementController); the server
	only validates what earns rewards and replicates cosmetic state:

	  - GrappleState("Attach", anchor, point): alive, anchor is a CanQuery BasePart tagged GrappleAnchor,
	    point near the anchor, root within MaxRange + tolerance, line of sight from root or head, and not
	    inside the release cooldown. Valid -> GrappleCredit.Attach, GrapplePhase = "Attached", GrapplePoint.
	  - GrappleState("Release"): GrappleCredit.Release (min attach time from Config/Economy),
	    GrapplePhase = "Idle", GrapplePoint cleared, cooldown starts.
	  - MovementState(state): validated against Types.MoveState, throttled, written to MoveState.

	Credit is cleared on landing after a release (10 Hz raycast poll of players holding credit), death,
	respawn, fall recovery (ArenaService.Recovered or the RecoveredAt attribute), round reset
	(MatchService.RoundReset if present) and DestructionService.AnchorRemoved for the attached anchor.
	Grounded while still attached does not clear the attach (pulls may start from the floor).

	Also registers the "KartonLowStance" collision group the client uses for the upper body while sliding
	(it does not collide with Default, so only the HumanoidRootPart sets the slide height).

	Gravity (Build 02): the only writer of Workspace.Gravity. Start sets Movement.Gravity (TEMP) once;
	MovementService.SetGravity(g?) is the hook for a later Low Gravity event (nil restores the config value).
	The client derives jump speeds from Workspace.Gravity, so jump heights follow automatically.
	Lower gravity only lengthens airtime: credit still expires by time (Economy.GrappleReleaseWindow) and
	still clears on landing, so the release float needs no extra server rule.

	Times use os.clock() on the server.
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Economy = require(Shared.Config.Economy)
local GrappleCredit = require(Shared.Rules.GrappleCredit)
local Movement = require(Shared.Config.Movement)
local Net = require(Shared.Net)
local TagsModule = require(Shared.Tags)
local Types = require(Shared.Types)

local Tags = TagsModule.Tags
local Attributes = TagsModule.Attributes

local LOW_COLLISION_GROUP = "KartonLowStance"
local AIRBORNE_EXTRA = 1.5 -- TEMP ray length beyond HipHeight + root half-height
local MIN_STATE_INTERVAL = 0.05 -- TEMP drop MovementState reports faster than this (client sends <= 10/s)

local VALID_MOVE_STATES: { [string]: boolean } = {
	Ground = true,
	Sprint = true,
	Slide = true,
	Air = true,
	WallRun = true,
	Grapple = true,
}

type PlayerState = {
	credit: GrappleCredit.Credit,
	anchor: BasePart?, -- currently attached anchor (validated)
	lastReleaseAt: number,
	lastStateAt: number,
	pendingMoveState: string?, -- newest report waiting for the throttle interval
	moveStateFlushScheduled: boolean,
	charConns: { RBXScriptConnection },
}

local MovementService = {}

local registry: { [string]: any } = {}
local states: { [Player]: PlayerState } = {}

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

local function refreshRayFilter()
	local list: { Instance } = {}
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(list, p.Character)
		end
	end
	for _, inst in CollectionService:GetTagged(Tags.Cosmetic) do
		table.insert(list, inst)
	end
	for _, inst in CollectionService:GetTagged(Tags.PracticeTarget) do
		table.insert(list, inst)
	end
	rayParams.FilterDescendantsInstances = list
end

local function getState(player: Player): PlayerState
	local s = states[player]
	if not s then
		s = {
			credit = GrappleCredit.new(),
			anchor = nil,
			lastReleaseAt = -math.huge,
			lastStateAt = -math.huge,
			pendingMoveState = nil,
			moveStateFlushScheduled = false,
			charConns = {},
		}
		states[player] = s
	end
	return s
end

local function getParts(player: Player): (Model?, Humanoid?, BasePart?)
	local character = player.Character
	if not character then
		return nil, nil, nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or not root or not root:IsA("BasePart") then
		return character, nil, nil
	end
	return character, humanoid, root
end

local function setGrappleAttributes(player: Player, phase: Types.GrapplePhase, point: Vector3?)
	local character = player.Character
	if character then
		character:SetAttribute(Attributes.GrapplePhase, phase)
		character:SetAttribute(Attributes.GrapplePoint, point)
	end
end

local function lineOfSight(from: Vector3, anchor: BasePart, point: Vector3): boolean
	local result = Workspace:Raycast(from, point - from, rayParams)
	if not result then
		return true
	end
	return result.Instance == anchor
		or result.Instance:IsDescendantOf(anchor)
		or (result.Position - point).Magnitude < 1
end

------------------------------------------------------------------------------------------------------
-- Public API

function MovementService.IsAirborne(player: Player): boolean
	local _, humanoid, root = getParts(player)
	if not humanoid or not root then
		return false
	end
	refreshRayFilter()
	local length = humanoid.HipHeight + root.Size.Y / 2 + AIRBORNE_EXTRA
	-- Raycasts skip CanQuery = false parts on their own; characters and Cosmetic are excluded.
	return Workspace:Raycast(root.Position, Vector3.new(0, -length, 0), rayParams) == nil
end

-- The only writer of Workspace.Gravity. nil restores Config/Movement.Gravity. Replicates to clients.
function MovementService.SetGravity(gravity: number?)
	local g = gravity or Movement.Gravity
	if typeof(g) ~= "number" or g ~= g or g <= 0 then
		warn(`[Karton] MovementService.SetGravity: ignoring invalid gravity {g}`)
		return
	end
	Workspace.Gravity = g
end

function MovementService.ClearCredit(player: Player, reason: string)
	local s = states[player]
	if not s then
		return
	end
	local _ = reason -- diagnostics only
	local wasAttached = s.anchor ~= nil or GrappleCredit.IsAttached(s.credit)
	GrappleCredit.Clear(s.credit)
	s.anchor = nil
	if wasAttached then
		setGrappleAttributes(player, "Idle", nil)
	end
end

function MovementService.GetKillEvidence(player: Player): Types.KillEvidence
	local s = states[player]
	local since: number? = nil
	if s then
		since = GrappleCredit.SinceRelease(s.credit, os.clock(), Economy.GrappleReleaseWindow)
	end
	return {
		Airborne = MovementService.IsAirborne(player),
		GrappleRelease = since ~= nil,
		SinceRelease = since,
	}
end

------------------------------------------------------------------------------------------------------
-- Remote handlers

local function onAttach(player: Player, anchor: any, point: any)
	local s = getState(player)
	local cfg = Movement.Grapple
	local now = os.clock()
	if typeof(anchor) ~= "Instance" or not anchor:IsA("BasePart") or typeof(point) ~= "Vector3" then
		return
	end
	local part = anchor :: BasePart
	local p = point :: Vector3
	if p.X ~= p.X or p.Y ~= p.Y or p.Z ~= p.Z then
		return -- NaN
	end
	local _, humanoid, root = getParts(player)
	if not humanoid or not root or humanoid.Health <= 0 then
		return
	end
	if not CollectionService:HasTag(part, Tags.GrappleAnchor) or not part.CanQuery then
		return
	end
	if not part:IsDescendantOf(Workspace) then
		return
	end
	if now - s.lastReleaseAt < cfg.Cooldown - cfg.ServerCooldownTolerance then
		return
	end
	if (p - part.Position).Magnitude > part.Size.Magnitude / 2 + cfg.ServerPointTolerance then
		return
	end
	if (p - root.Position).Magnitude > cfg.MaxRange + cfg.ServerRangeTolerance then
		return
	end
	refreshRayFilter()
	local head = (player.Character :: Model):FindFirstChild("Head")
	local visible = lineOfSight(root.Position, part, p)
	if not visible and head and head:IsA("BasePart") then
		visible = lineOfSight(head.Position, part, p)
	end
	if not visible then
		return
	end
	GrappleCredit.Attach(s.credit, now)
	s.anchor = part
	setGrappleAttributes(player, "Attached", p)
end

local function onRelease(player: Player)
	local s = getState(player)
	local now = os.clock()
	s.lastReleaseAt = now
	if s.anchor == nil and not GrappleCredit.IsAttached(s.credit) then
		return -- attach was rejected or already cleared (death, respawn, anchor removed)
	end
	GrappleCredit.Release(s.credit, now, Economy.GrappleMinAttachTime)
	s.anchor = nil
	setGrappleAttributes(player, "Idle", nil)
end

local function onGrappleState(player: Player, report: any, anchor: any, point: any)
	if report == "Attach" then
		onAttach(player, anchor, point)
	elseif report == "Release" then
		onRelease(player)
	end
end

local GROUNDED_STATES: { [string]: boolean } = { Ground = true, Sprint = true, Slide = true }

local function onMovementState(player: Player, state: any)
	if typeof(state) ~= "string" or not VALID_MOVE_STATES[state] then
		return
	end
	local s = getState(player)
	-- A grounded report from the owner can only take credit away, never grant it, so trust it
	-- (catches one-frame bunny-hop landings the server raycast might miss).
	if GROUNDED_STATES[state] and s.credit.releasedAt ~= nil then
		MovementService.ClearCredit(player, "Landed")
	end
	-- Throttled, but the newest report always lands: one that arrives too soon is applied when the
	-- interval passes, so network jitter cannot leave a stale MoveState (remote poses read it).
	s.pendingMoveState = state
	if s.moveStateFlushScheduled then
		return
	end
	local function flush()
		s.moveStateFlushScheduled = false
		local latest = s.pendingMoveState
		s.pendingMoveState = nil
		if latest == nil or states[player] ~= s then
			return
		end
		s.lastStateAt = os.clock()
		local character = player.Character
		if character then
			character:SetAttribute(Attributes.MoveState, latest)
		end
	end
	local wait = MIN_STATE_INTERVAL - (os.clock() - s.lastStateAt)
	if wait <= 0 then
		flush()
	else
		s.moveStateFlushScheduled = true
		task.delay(wait, flush)
	end
end

------------------------------------------------------------------------------------------------------
-- Lifecycle

local function onCharacterAdded(player: Player, character: Model)
	local s = getState(player)
	for _, conn in s.charConns do
		conn:Disconnect()
	end
	table.clear(s.charConns)
	MovementService.ClearCredit(player, "Respawn")
	character:SetAttribute(Attributes.GrapplePhase, "Idle")
	character:SetAttribute(Attributes.GrapplePoint, nil)
	character:SetAttribute(Attributes.MoveState, "Ground")

	local humanoid = character:WaitForChild("Humanoid", 10)
	if player.Character ~= character then
		return
	end
	if humanoid and humanoid:IsA("Humanoid") then
		table.insert(
			s.charConns,
			(humanoid :: Humanoid).Died:Connect(function()
				MovementService.ClearCredit(player, "Died")
			end)
		)
	end
	table.insert(
		s.charConns,
		character:GetAttributeChangedSignal(Attributes.RecoveredAt):Connect(function()
			MovementService.ClearCredit(player, "Recovered")
		end)
	)
end

local function onPlayerAdded(player: Player)
	getState(player)
	player.CharacterAdded:Connect(function(character)
		onCharacterAdded(player, character)
	end)
	if player.Character then
		task.spawn(onCharacterAdded, player, player.Character)
	end
end

local function onPlayerRemoving(player: Player)
	local s = states[player]
	if s then
		for _, conn in s.charConns do
			conn:Disconnect()
		end
	end
	states[player] = nil
end

local function pollLanding()
	local now = os.clock()
	for player, s in states do
		if s.credit.releasedAt ~= nil and not GrappleCredit.IsAttached(s.credit) then
			if GrappleCredit.SinceRelease(s.credit, now, Economy.GrappleReleaseWindow) == nil then
				GrappleCredit.Clear(s.credit) -- expired
			elseif not MovementService.IsAirborne(player) then
				MovementService.ClearCredit(player, "Landed")
			end
		end
	end
end

local function onAnchorRemoved(anchor: BasePart)
	for player, s in states do
		if s.anchor == anchor then
			MovementService.ClearCredit(player, "AnchorRemoved")
		end
	end
end

local function connectOptionalSignal(serviceName: string, signalName: string, callback: (...any) -> ())
	local service = registry[serviceName]
	local signal = if type(service) == "table" then service[signalName] else nil
	if type(signal) == "table" and type(signal.Connect) == "function" then
		signal:Connect(callback)
	end
end

function MovementService.Init(reg: { [string]: any })
	registry = reg
end

function MovementService.Start()
	MovementService.SetGravity(nil)

	local ok, err = pcall(function()
		if not PhysicsService:IsCollisionGroupRegistered(LOW_COLLISION_GROUP) then
			PhysicsService:RegisterCollisionGroup(LOW_COLLISION_GROUP)
		end
		PhysicsService:CollisionGroupSetCollidable(LOW_COLLISION_GROUP, "Default", false)
	end)
	if not ok then
		warn(`[Karton] MovementService: could not register {LOW_COLLISION_GROUP}: {err}`)
	end

	Net.Event("GrappleState").OnServerEvent:Connect(onGrappleState)
	Net.Event("MovementState").OnServerEvent:Connect(onMovementState)

	connectOptionalSignal("DestructionService", "AnchorRemoved", function(anchor: any)
		if typeof(anchor) == "Instance" and anchor:IsA("BasePart") then
			onAnchorRemoved(anchor)
		end
	end)
	connectOptionalSignal("ArenaService", "Recovered", function(player: any)
		if typeof(player) == "Instance" and player:IsA("Player") then
			MovementService.ClearCredit(player, "Recovered")
		end
	end)
	connectOptionalSignal("MatchService", "RoundReset", function()
		for player in states do
			MovementService.ClearCredit(player, "RoundReset")
		end
	end)

	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	for _, player in Players:GetPlayers() do
		onPlayerAdded(player)
	end

	-- Every frame, but only players holding release credit are raycast.
	RunService.Heartbeat:Connect(pollLanding)
end

return MovementService
