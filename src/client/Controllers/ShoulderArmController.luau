--!strict
--[[
	ShoulderArmController (owner: karton-characters)

	Poses every character's third-person shoulder arm ("KartonArm3P", built by EquipmentService)
	and draws its cable. Cosmetic only; never touches movement or pull forces.

	Phase source:
	  - Local player: MovementController.Grapple (Phase / Point), no network delay.
	  - Everyone else: replicated character attributes GrapplePhase / GrapplePoint. The server only
	    writes "Attached" and "Idle", so the swing-out and reel-in are timed here on each client.

	Timeline per character (TEMP timings from Config.Movement.Grapple):
	  deploy 0 -> 1 over DeployTime when the grapple goes Deploying/Attached (arm swings over the
	  left shoulder), the cable shoots from ClawTip to the anchor, holds while Attached, reels back
	  over RetractTime on any end, then the arm folds back down.

	Cable: a Beam from the arm's ClawTip to an Attachment parented to workspace.Terrain (anchor end).
	Both are client-local and destroyed on death, character removal or player leave.
	The local player never sees their own 3P rifle, arm or cable while the first-person viewmodel is
	active (LocalTransparencyModifier = 1 each frame; no 3P cable is created for the local player).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Movement = require(Shared.Config.Movement)
local ShoulderArmModel = require(Shared.Equipment.ShoulderArmModel)
local TagsModule = require(Shared.Tags)

local Attributes = TagsModule.Attributes

local RIFLE_NAME = "KartonRifle3P"
local ARM_NAME = "KartonArm3P"

-- TEMP look values.
local CABLE_COLOR = Color3.fromRGB(255, 226, 120)
local CABLE_WIDTH_CLAW = 0.06
local CABLE_WIDTH_ANCHOR = 0.1
local FOLD_TIME = 0.18 -- arm fold after the cable is back in

type CharState = {
	player: Player,
	character: Model,
	isLocal: boolean,
	arm: Model?,
	rig: ShoulderArmModel.Rig?,
	beam: Beam?,
	anchorAtt: Attachment?,
	deploy: number, -- 0 folded .. 1 aimed
	cable: number, -- 0 at the claw .. 1 at the anchor
	lastPoint: Vector3?,
	conns: { RBXScriptConnection },
	dead: boolean,
}

local ShoulderArmController = {
	Priority = 70,
}

local localPlayer = Players.LocalPlayer
local MovementController: any = nil
local ViewmodelController: any = nil
local states: { [Model]: CharState } = {}
local started = false

local function destroyCable(st: CharState)
	if st.beam then
		st.beam:Destroy()
		st.beam = nil
	end
	if st.anchorAtt then
		st.anchorAtt:Destroy()
		st.anchorAtt = nil
	end
end

local function cleanup(character: Model)
	local st = states[character]
	if not st then
		return
	end
	states[character] = nil
	destroyCable(st)
	for _, c in st.conns do
		c:Disconnect()
	end
	table.clear(st.conns)
end

local function ensureCable(st: CharState, rig: ShoulderArmModel.Rig): (Beam, Attachment)
	local att = st.anchorAtt
	if not att or att.Parent == nil then
		local a = Instance.new("Attachment")
		a.Name = `KartonCableAnchor_{st.player.UserId}`
		a.Parent = Workspace.Terrain
		st.anchorAtt = a
		att = a
	end
	local beam = st.beam
	if not beam or beam.Parent == nil then
		local b = Instance.new("Beam")
		b.Name = "KartonCable"
		b.Color = ColorSequence.new(CABLE_COLOR)
		b.LightEmission = 0.4
		b.Width0 = CABLE_WIDTH_CLAW
		b.Width1 = CABLE_WIDTH_ANCHOR
		b.FaceCamera = true
		b.Segments = 1
		b.Transparency = NumberSequence.new(0)
		b.Parent = rig.model
		st.beam = b
		beam = b
	end
	local bb = beam :: Beam
	local aa = att :: Attachment
	bb.Attachment0 = rig.tip
	bb.Attachment1 = aa
	return bb, aa
end

local function readPhase(st: CharState): (string, Vector3?)
	if st.isLocal and MovementController then
		local g = MovementController.Grapple
		return g.Phase, g.Point
	end
	local phase = st.character:GetAttribute(Attributes.GrapplePhase)
	local point = st.character:GetAttribute(Attributes.GrapplePoint)
	return if type(phase) == "string" then phase else "Idle",
		if typeof(point) == "Vector3" then point else nil
end

local function viewmodelActive(): boolean
	if ViewmodelController and type(ViewmodelController.IsActive) == "function" then
		return ViewmodelController.IsActive() == true
	end
	return false
end

local function hideLocal(character: Model, hidden: boolean)
	local value = if hidden then 1 else 0
	for _, name in { RIFLE_NAME, ARM_NAME } do
		local container = character:FindFirstChild(name)
		if container then
			for _, d in container:GetDescendants() do
				if d:IsA("BasePart") then
					d.LocalTransparencyModifier = value
				end
			end
		end
	end
end

local function updateCharacter(st: CharState, dt: number)
	if st.dead then
		return
	end
	-- Find (or lose) the arm; the server adds it a moment after the character spawns.
	local arm = st.arm
	if not arm or arm.Parent ~= st.character then
		destroyCable(st)
		st.arm = nil
		st.rig = nil
		local found = st.character:FindFirstChild(ARM_NAME)
		if found and found:IsA("Model") then
			local rig = ShoulderArmModel.GetRig(found)
			if rig then
				st.arm = found
				st.rig = rig
			end
		end
	end
	local rig = st.rig
	if not rig then
		return
	end

	local phase, point = readPhase(st)
	local active = phase == "Deploying" or phase == "Attached"
	if point then
		st.lastPoint = point
	end
	local g = Movement.Grapple

	-- Cable: shoots out once the arm is mostly up, holds while attached, reels in on any end.
	if active and st.lastPoint then
		if st.deploy > 0.6 then
			local rate = 1 / math.max(g.DeployTime, 0.05)
			st.cable = math.min(1, st.cable + dt * rate * 1.5)
		end
	else
		st.cable = math.max(0, st.cable - dt / math.max(g.RetractTime, 0.05))
	end
	-- Arm: up while active or while the cable is still out, then fold.
	local wantUp = active or st.cable > 0
	if wantUp then
		st.deploy = math.min(1, st.deploy + dt / math.max(g.DeployTime, 0.05))
	else
		st.deploy = math.max(0, st.deploy - dt / FOLD_TIME)
	end

	local target = st.lastPoint
	local extend = if active then 1 else st.cable
	local open = if active then 1 else st.cable
	ShoulderArmModel.Pose(rig, st.deploy, if st.deploy > 0 then target else nil, extend, open)

	-- The local player sees the viewmodel cable instead of this one.
	local showCable = not st.isLocal and st.cable > 0 and target ~= nil
	if showCable then
		local beam, att = ensureCable(st, rig)
		local tipPos = rig.tip.WorldPosition
		att.WorldPosition = tipPos:Lerp(target :: Vector3, st.cable)
		beam.Enabled = true
	else
		if st.beam then
			st.beam.Enabled = false
		end
		if st.cable <= 0 and not active then
			st.lastPoint = nil
		end
	end
end

local function track(player: Player, character: Model)
	cleanup(character)
	local st: CharState = {
		player = player,
		character = character,
		isLocal = player == localPlayer,
		arm = nil,
		rig = nil,
		beam = nil,
		anchorAtt = nil,
		deploy = 0,
		cable = 0,
		lastPoint = nil,
		conns = {},
		dead = false,
	}
	states[character] = st

	local function onDied()
		st.dead = true
		destroyCable(st)
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		table.insert(st.conns, humanoid.Died:Connect(onDied))
		if humanoid.Health <= 0 then
			onDied()
		end
	else
		table.insert(
			st.conns,
			character.ChildAdded:Connect(function(child)
				if child:IsA("Humanoid") then
					table.insert(st.conns, child.Died:Connect(onDied))
				end
			end)
		)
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

local function step(dt: number)
	for character, st in states do
		if character.Parent == nil then
			cleanup(character)
			continue
		end
		local ok, err = pcall(updateCharacter, st, dt)
		if not ok then
			warn(`[Karton] ShoulderArmController: {err}`)
			st.dead = true -- stop posing this character; its cable goes with it
			destroyCable(st)
		end
	end
	local character = localPlayer.Character
	if character then
		hideLocal(character, viewmodelActive())
	end
end

function ShoulderArmController.Init(registry: { [string]: any })
	MovementController = registry.MovementController
	ViewmodelController = registry.ViewmodelController
end

function ShoulderArmController.Start()
	if started then
		return
	end
	started = true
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
	RunService.RenderStepped:Connect(step)
end

return ShoulderArmController
