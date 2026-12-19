--!strict
--[[
	DestructionService (karton-world)

	Server-authoritative breakable parts. A part is breakable when it has the Destructible tag AND a
	Health attribute (Shared.Tags). Breaking hides it (no collision, no queries, invisible) instead of
	destroying it, so ResetAll can restore the exact original state. Property and tag changes replicate,
	so late joiners see the current arena state.

	API (docs/BUILD01_INTERFACES.md):
		DestructionService.ApplyDamage(part, amount, attacker?) -> boolean   -- true if this call broke it
		DestructionService.ResetAll()                                         -- round reset
		DestructionService.AnchorRemoved: Signal<BasePart>                    -- a GrappleAnchor broke
	Extra:
		DestructionService.IsBroken(part) -> boolean

	Debris: at most Arena.Debris.PiecesPerBreak cosmetic pieces per break and Arena.Debris.MaxLive in
	total, each removed by Debris after Arena.Debris.Lifetime seconds.
	Solo practice: a broken part restores itself after Arena.PracticeAutoResetSeconds (TEMP).
]]

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local ArenaConfig = require(Shared.Config.Arena)
local Signal = require(Shared.Util.Signal)
local TagsModule = require(Shared.Tags)

local Tags = TagsModule.Tags
local Attributes = TagsModule.Attributes

type Original = {
	Health: number,
	Transparency: number,
	CanCollide: boolean,
	CanQuery: boolean,
	CanTouch: boolean,
	WasAnchor: boolean,
}

local DestructionService = {
	Priority = 6, -- after ArenaService builds the parts
	AnchorRemoved = Signal.new() :: Signal.Signal<BasePart>,
}

local originals: { [BasePart]: Original } = {}
local broken: { [BasePart]: boolean } = {}
local generation: { [BasePart]: number } = {} -- bumps on every restore; stale auto-resets do nothing
local liveDebris = 0
local debrisFolder: Folder? = nil

local function register(instance: Instance)
	if not instance:IsA("BasePart") or originals[instance] then
		return
	end
	local health = instance:GetAttribute(Attributes.Health)
	if type(health) ~= "number" then
		return
	end
	originals[instance] = {
		Health = health,
		Transparency = instance.Transparency,
		CanCollide = instance.CanCollide,
		CanQuery = instance.CanQuery,
		CanTouch = instance.CanTouch,
		WasAnchor = CollectionService:HasTag(instance, Tags.GrappleAnchor),
	}
	generation[instance] = 0
end

local function getDebrisFolder(): Folder
	local folder = debrisFolder
	if folder and folder.Parent then
		return folder
	end
	local created = Instance.new("Folder")
	created.Name = "KartonDebris"
	created.Parent = Workspace
	debrisFolder = created
	return created
end

local function spawnDebris(part: BasePart)
	local cfg = ArenaConfig.Debris
	local count = math.min(cfg.PiecesPerBreak, cfg.MaxLive - liveDebris)
	if count <= 0 then
		return
	end
	local folder = getDebrisFolder()
	local size = part.Size
	for _ = 1, count do
		local piece = Instance.new("Part")
		piece.Name = "DebrisPiece"
		piece.Size =
			Vector3.new(0.6 + math.random() * 0.8, 0.6 + math.random() * 0.8, 0.2 + math.random() * 0.3)
		local offset = Vector3.new(
			(math.random() - 0.5) * size.X,
			(math.random() - 0.5) * size.Y,
			(math.random() - 0.5) * size.Z
		)
		piece.CFrame = part.CFrame
			* CFrame.new(offset)
			* CFrame.Angles(math.random() * 6.28, math.random() * 6.28, math.random() * 6.28)
		piece.Color = ArenaConfig.Colors.Debris
		piece.Material = part.Material
		piece.Transparency = part.Transparency
		piece.CanCollide = false
		piece.CanQuery = false
		piece.CanTouch = false
		piece.Massless = true
		piece.CastShadow = false
		piece.Anchored = false
		CollectionService:AddTag(piece, Tags.Cosmetic)
		piece.Parent = folder
		local dir = (piece.Position - part.Position)
		if dir.Magnitude < 0.01 then
			dir = Vector3.yAxis
		end
		piece.AssemblyLinearVelocity = dir.Unit * cfg.Speed + Vector3.new(0, cfg.Speed * 0.5, 0)
		liveDebris += 1
		piece.Destroying:Connect(function()
			liveDebris -= 1
		end)
		Debris:AddItem(piece, cfg.Lifetime)
	end
end

local function restore(part: BasePart)
	local original = originals[part]
	if not original then
		return
	end
	generation[part] += 1
	broken[part] = nil
	part.Transparency = original.Transparency
	part.CanCollide = original.CanCollide
	part.CanQuery = original.CanQuery
	part.CanTouch = original.CanTouch
	part:SetAttribute(Attributes.Health, original.Health)
	if original.WasAnchor then
		CollectionService:AddTag(part, Tags.GrappleAnchor)
	end
end

local function overlapsCharacter(part: BasePart): boolean
	local characters = {}
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(characters, player.Character)
		end
	end
	if #characters == 0 then
		return false
	end
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = characters
	return #Workspace:GetPartBoundsInBox(part.CFrame, part.Size, params) > 0
end

-- Solo practice only: restore after a delay, waiting while a player stands inside the part.
local function schedulePracticeRestore(part: BasePart)
	local gen = generation[part]
	task.delay(ArenaConfig.PracticeAutoResetSeconds, function()
		-- Wait as long as someone stands inside it (never restore collision onto a player).
		while generation[part] == gen and broken[part] and overlapsCharacter(part) do
			task.wait(0.5)
		end
		if generation[part] == gen and broken[part] then
			restore(part)
		end
	end)
end

local function breakPart(part: BasePart, original: Original)
	broken[part] = true
	part:SetAttribute(Attributes.Health, 0)
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Transparency = 1
	spawnDebris(part)
	if original.WasAnchor then
		CollectionService:RemoveTag(part, Tags.GrappleAnchor)
		DestructionService.AnchorRemoved:Fire(part)
	end
	if #Players:GetPlayers() <= 1 then
		schedulePracticeRestore(part)
	end
end

function DestructionService.ApplyDamage(part: BasePart, amount: number, _attacker: Player?): boolean
	local original = originals[part]
	if not original or broken[part] or not CollectionService:HasTag(part, Tags.Destructible) then
		return false
	end
	if type(amount) ~= "number" or amount ~= amount or amount <= 0 then
		return false
	end
	local health = part:GetAttribute(Attributes.Health)
	local current = if type(health) == "number" then health else original.Health
	local remaining = current - amount
	if remaining > 0 then
		part:SetAttribute(Attributes.Health, remaining)
		return false
	end
	breakPart(part, original)
	return true
end

function DestructionService.IsBroken(part: BasePart): boolean
	return broken[part] == true
end

function DestructionService.ResetAll()
	for part in originals do
		if part.Parent then
			restore(part)
		else
			originals[part] = nil
			broken[part] = nil
			generation[part] = nil
		end
	end
	local folder = debrisFolder
	if folder then
		folder:ClearAllChildren()
	end
end

local matchService: any = nil

function DestructionService.Init(registry: { [string]: any })
	matchService = registry.MatchService
	for _, instance in CollectionService:GetTagged(Tags.Destructible) do
		register(instance)
	end
	CollectionService:GetInstanceAddedSignal(Tags.Destructible):Connect(register)
end

function DestructionService.Start()
	local count = 0
	for _ in originals do
		count += 1
	end
	-- Match also calls ResetAll on round reset; ResetAll is idempotent, so this is only a safety net.
	local roundReset = matchService and matchService.RoundReset
	if roundReset then
		roundReset:Connect(DestructionService.ResetAll)
	end
	print(`[Karton] DestructionService: {count} destructible parts`)
end

return DestructionService
