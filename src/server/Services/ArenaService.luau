--!strict
--[[
	ArenaService (karton-world)

	Builds the practice arena from Shared.Config.Arena into Workspace."KartonArena" during Init
	(no yields), so spawns and the target spot exist before MatchService runs. Tags gameplay parts
	through Shared.Tags. Owns fall recovery: below FallY a character is moved to a safe recovery point
	(no death, no respawn wait), its velocity zeroed, `RecoveredAt` set and `Recovered` fired.

	API (docs/BUILD01_INTERFACES.md):
		ArenaService.GetSpawns(group: string?): { BasePart }
		ArenaService.GetPracticeTargetSpawn(): BasePart?
		ArenaService.FallY: number
		ArenaService.Recovered: Signal<Player>
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local ArenaConfig = require(Shared.Config.Arena)
local Signal = require(Shared.Util.Signal)
local TagsModule = require(Shared.Tags)

local Tags = TagsModule.Tags
local Attributes = TagsModule.Attributes

local ROOT_STAND_HEIGHT = 3.5 -- floor -> HumanoidRootPart center for a default R15 (TEMP, rig may change)
local RECOVERY_COOLDOWN = 0.5 -- ignore stale below-FallY positions right after a teleport

local ArenaService = {
	Priority = 5, -- before DestructionService (6) and MatchService (50)
	FallY = ArenaConfig.Origin.Y - ArenaConfig.FallDepth,
	Recovered = Signal.new() :: Signal.Signal<Player>,
	Folder = nil :: Folder?,
}

local spawns: { BasePart } = {}
local targetSpawn: BasePart? = nil
local lastRecovery: { [Player]: number } = {}

local ROLE_TAG: { [string]: string } = {
	WallRun = Tags.WallRun,
	GrappleAnchor = Tags.GrappleAnchor,
	Destructible = Tags.Destructible,
	Spawn = Tags.Spawn,
	TargetSpawn = Tags.PracticeTargetSpawn,
	Cosmetic = Tags.Cosmetic,
}

local function toWorld(localPos: Vector3): Vector3
	return ArenaConfig.Origin + localPos
end

local function buildPart(spec: ArenaConfig.PartSpec, parent: Instance): BasePart
	local part = Instance.new("Part")
	part.Name = spec.Name
	part.Anchored = true
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Color = spec.Color
	part.Material = spec.Material or Enum.Material.SmoothPlastic
	part.Transparency = spec.Transparency or 0
	part.CastShadow = spec.Role ~= "Cosmetic"

	if spec.From and spec.To and spec.Width then
		-- Sloped slab: top surface runs from From to To.
		local from, to = toWorld(spec.From), toWorld(spec.To)
		local thickness = 1
		local length = (to - from).Magnitude
		local cf = CFrame.lookAt((from + to) / 2, to)
		part.Size = Vector3.new(spec.Width, thickness, length)
		part.CFrame = cf * CFrame.new(0, -thickness / 2, 0)
	elseif spec.Min and spec.Max then
		local min, max = spec.Min, spec.Max
		local size = max - min
		local center = toWorld((min + max) / 2)
		if spec.Shape == "Ball" then
			part.Shape = Enum.PartType.Ball
		end
		part.Size = size
		if spec.Facing then
			part.CFrame = CFrame.lookAt(center, center + spec.Facing)
		else
			part.CFrame = CFrame.new(center)
		end
	else
		warn(`[Karton] ArenaService: part {spec.Name} has neither Min/Max nor From/To/Width`)
	end

	local role = spec.Role
	if role == "Cosmetic" or role == "TargetSpawn" then
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.Massless = true
	end
	if role == "GrappleAnchor" then
		local light = Instance.new("PointLight")
		light.Color = spec.Color
		light.Range = 16
		light.Brightness = 2
		light.Parent = part
	end
	if spec.SpawnGroup then
		part:SetAttribute(Attributes.SpawnGroup, spec.SpawnGroup)
	end
	if spec.Health then
		part:SetAttribute(Attributes.Health, spec.Health)
	end

	part.Parent = parent
	local tag = ROLE_TAG[role]
	if tag then
		CollectionService:AddTag(part, tag)
	end
	if role == "Spawn" then
		table.insert(spawns, part)
	elseif role == "TargetSpawn" then
		targetSpawn = part
	end
	return part
end

local function build()
	if Workspace:FindFirstChild(ArenaConfig.FolderName) then
		warn(
			`[Karton] ArenaService: Workspace already has a {ArenaConfig.FolderName}; building another beside it`
		)
	end
	local folder = Instance.new("Folder")
	folder.Name = ArenaConfig.FolderName
	for _, spec in ArenaConfig.Parts do
		buildPart(spec, folder)
	end
	folder.Parent = Workspace
	ArenaService.Folder = folder
	print(`[Karton] ArenaService: built {#ArenaConfig.Parts} parts at {ArenaConfig.Origin}, {#spawns} spawns`)
end

function ArenaService.GetSpawns(group: string?): { BasePart }
	local result = {}
	for _, pad in spawns do
		if pad.Parent and (group == nil or pad:GetAttribute(Attributes.SpawnGroup) == group) then
			table.insert(result, pad)
		end
	end
	return result
end

function ArenaService.GetPracticeTargetSpawn(): BasePart?
	return targetSpawn
end

-- Safe standing CFrame (for the HumanoidRootPart / character pivot) to recover a faller at `worldPos`.
function ArenaService.GetRecoveryCFrame(worldPos: Vector3): CFrame
	local localPos = worldPos - ArenaConfig.Origin
	local xz = Vector2.new(localPos.X, localPos.Z)
	local chosen: ArenaConfig.RecoveryPoint? = nil
	local best = math.huge
	for _, point in ArenaConfig.RecoveryPoints do
		local zmin, zmax = point.ZoneMin, point.ZoneMax
		if zmin and zmax then
			if xz.X >= zmin.X and xz.X <= zmax.X and xz.Y >= zmin.Y and xz.Y <= zmax.Y then
				chosen = point
				break
			end
		else
			local d = (Vector2.new(point.Position.X, point.Position.Z) - xz).Magnitude
			if d < best then
				best = d
				chosen = point
			end
		end
	end
	assert(chosen, "Arena config needs at least one recovery point without a zone")
	local pos = toWorld(chosen.Position) + Vector3.new(0, ROOT_STAND_HEIGHT, 0)
	return CFrame.lookAt(pos, pos + chosen.Facing)
end

local function recover(player: Player, character: Model, root: BasePart)
	local now = os.clock()
	local last = lastRecovery[player]
	if last and now - last < RECOVERY_COOLDOWN then
		return
	end
	lastRecovery[player] = now
	character:PivotTo(ArenaService.GetRecoveryCFrame(root.Position))
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	character:SetAttribute(Attributes.RecoveredAt, Workspace:GetServerTimeNow())
	ArenaService.Recovered:Fire(player)
end

local function checkFalls()
	local fallY = ArenaService.FallY
	for _, player in Players:GetPlayers() do
		local character = player.Character
		if not character then
			continue
		end
		local root = character:FindFirstChild("HumanoidRootPart")
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if root and root:IsA("BasePart") and humanoid and humanoid.Health > 0 and root.Position.Y < fallY then
			recover(player, character, root)
		end
	end
end

function ArenaService.Init(_registry: { [string]: any })
	build()
end

function ArenaService.Start()
	Players.PlayerRemoving:Connect(function(player)
		lastRecovery[player] = nil
	end)
	RunService.Heartbeat:Connect(checkFalls)
end

return ArenaService
