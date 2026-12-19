--!strict
--[[
	PracticeTargetService (karton-match)

	One bright orange, lanky practice dummy on ArenaService.GetPracticeTargetSpawn(), facing down the
	shot lane. Present only while MatchService.Phase == "Practice". Built from parts at runtime.

	Each life: LifeIds.Assign + WeaponService.RegisterTarget(model, true). On death it is removed and a
	new model with a NEW LifeId appears after Config.Match.PracticeTarget.RespawnDelay (TEMP).
	Shots resolve through WeaponService like any player; EconomyService pays practice money.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local TagsModule = require(Shared.Tags)
local Teams = require(Shared.Config.Teams)
local MatchConfig = require(Shared.Config.Match)
local LifeIds = require(script.Parent.Parent.Lib.LifeIds)

local Tags = TagsModule.Tags

local PracticeTargetService = {
	Priority = 60, -- after MatchService (50) so PhaseChanged exists
}

local ArenaService
local WeaponService
local MatchService

local current: Model? = nil
local generation = 0 -- bumps on every spawn/despawn so stale respawn timers do nothing

local DARK = Color3.fromRGB(30, 30, 36)

-- Local layout, feet at y = 0, front = -Z (the spawn's LookVector). Lanky and thin. TEMP proportions.
type PartDef = { Name: string, Size: Vector3, Offset: Vector3, Color: Color3?, Cosmetic: boolean? }
local LAYOUT: { PartDef } = {
	{ Name = "LeftLeg", Size = Vector3.new(0.45, 3.2, 0.45), Offset = Vector3.new(-0.4, 1.6, 0) },
	{ Name = "RightLeg", Size = Vector3.new(0.45, 3.2, 0.45), Offset = Vector3.new(0.4, 1.6, 0) },
	{ Name = "Torso", Size = Vector3.new(1.4, 2.2, 0.6), Offset = Vector3.new(0, 4.3, 0) },
	{ Name = "LeftArm", Size = Vector3.new(0.35, 2.8, 0.35), Offset = Vector3.new(-0.95, 3.9, 0) },
	{ Name = "RightArm", Size = Vector3.new(0.35, 2.8, 0.35), Offset = Vector3.new(0.95, 3.9, 0) },
	{ Name = "Neck", Size = Vector3.new(0.3, 0.3, 0.3), Offset = Vector3.new(0, 5.55, 0) },
	{ Name = "Head", Size = Vector3.new(0.9, 1.0, 0.9), Offset = Vector3.new(0, 6.2, 0) },
	-- Visor so the facing reads; cosmetic, never blocks shots.
	{
		Name = "Visor",
		Size = Vector3.new(0.7, 0.25, 0.1),
		Offset = Vector3.new(0, 6.3, -0.47),
		Color = DARK,
		Cosmetic = true,
	},
}

local function build(base: CFrame): Model
	local model = Instance.new("Model")
	model.Name = "PracticeTarget"

	local root = Instance.new("Part")
	root.Name = "HumanoidRootPart"
	root.Size = Vector3.new(1.6, 2, 0.8)
	root.CFrame = base * CFrame.new(0, 3.4, 0)
	root.Anchored = true
	root.Transparency = 1
	root.CanCollide = false
	root.CanQuery = false -- shots hit the visible body, never the invisible root
	root.CanTouch = false
	root.Parent = model
	model.PrimaryPart = root

	for _, def in LAYOUT do
		local part = Instance.new("Part")
		part.Name = def.Name
		part.Size = def.Size
		part.CFrame = base * CFrame.new(def.Offset)
		part.Anchored = true
		part.Color = def.Color or Teams.Opponent.Color
		part.Material = Enum.Material.SmoothPlastic
		part.TopSurface = Enum.SurfaceType.Smooth
		part.BottomSurface = Enum.SurfaceType.Smooth
		part.CanTouch = false
		if def.Cosmetic then
			part.CanCollide = false
			part.CanQuery = false
			part.Massless = true
			CollectionService:AddTag(part, Tags.Cosmetic)
		end
		part.Parent = model
	end

	local humanoid = Instance.new("Humanoid")
	humanoid.MaxHealth = MatchConfig.PracticeTarget.MaxHealth
	humanoid.Health = MatchConfig.PracticeTarget.MaxHealth
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.BreakJointsOnDeath = false
	humanoid.RequiresNeck = false
	humanoid.Parent = model

	CollectionService:AddTag(model, Tags.PracticeTarget)
	return model
end

local function despawn()
	generation += 1
	local model = current
	current = nil
	if model then
		model:Destroy()
	end
end

local spawnTarget: () -> ()

local function scheduleRespawn(gen: number)
	task.delay(MatchConfig.PracticeTarget.RespawnDelay, function()
		if generation == gen and current == nil and MatchService.Phase == "Practice" then
			spawnTarget()
		end
	end)
end

spawnTarget = function()
	despawn()
	local pad = ArenaService.GetPracticeTargetSpawn()
	if not pad then
		warn("[Karton] PracticeTargetService: no PracticeTargetSpawn in the arena")
		return
	end
	-- Pad CFrame is on the floor; keep the facing flat.
	local look = pad.CFrame.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude < 1e-3 then
		flat = Vector3.new(0, 0, -1)
	end
	local pos = pad.Position
	local base = CFrame.lookAt(pos, pos + flat.Unit)

	local model = build(base)
	LifeIds.Assign(model)
	model.Parent = Workspace
	WeaponService.RegisterTarget(model, true)
	current = model
	local gen = generation

	local humanoid = model:FindFirstChildOfClass("Humanoid") :: Humanoid
	humanoid.Died:Once(function()
		task.delay(MatchConfig.PracticeTarget.RemoveDelay, function()
			if generation == gen and current == model then
				current = nil
				model:Destroy()
				scheduleRespawn(gen)
			end
		end)
	end)
end

local function onPhase(phase: string)
	if phase == "Practice" then
		if current == nil then
			spawnTarget()
		end
	else
		despawn()
	end
end

function PracticeTargetService.Init(registry)
	ArenaService = registry.ArenaService
	WeaponService = registry.WeaponService
	MatchService = registry.MatchService
end

function PracticeTargetService.Start()
	MatchService.PhaseChanged:Connect(onPhase)
	if MatchService.Phase == "Practice" then
		onPhase("Practice")
	end
end

function PracticeTargetService.Get(): Model?
	return current
end

return PracticeTargetService
