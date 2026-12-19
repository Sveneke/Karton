--!strict
--[[
	EquipmentService (owner: karton-characters)

	Gives every character its third-person cosmetic equipment, whoever loads the character
	(MatchService:LoadCharacter or default spawning):
	  - "KartonRifle3P": RifleModel welded to the right hand (R15 RightHand, R6 Right Arm), hip carry.
	  - "KartonArm3P": ShoulderArmModel welded flat to the upper back (R15 UpperTorso, R6 Torso).
	The arm's Motor6Ds stay in the folded pose here; every client poses them from the replicated
	GrapplePhase / GrapplePoint attributes (client/Controllers/ShoulderArmController).

	Cosmetic only: every part is Massless, CanCollide/CanQuery/CanTouch false and tagged Cosmetic,
	so nothing here changes hit detection, collisions or character mass.
	On death both containers are destroyed (BreakJointsOnDeath would otherwise drop them loose).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local RifleModel = require(Shared.Equipment.RifleModel)
local ShoulderArmModel = require(Shared.Equipment.ShoulderArmModel)
local WeaponTuning = require(Shared.Config.WeaponTuning)

local EquipmentService = {
	Priority = 60,
	RifleName = "KartonRifle3P",
	ArmName = "KartonArm3P",
}

-- TEMP look values.
local RIFLE_SCALE_3P = 0.7
local ARM_SCALE_3P = 0.85
local PART_WAIT = 10

local function findPart(character: Model, names: { string }, timeout: number): BasePart?
	local deadline = os.clock() + timeout
	repeat
		for _, name in names do
			local p = character:FindFirstChild(name)
			if p and p:IsA("BasePart") then
				return p
			end
		end
		task.wait(0.1)
	until os.clock() > deadline or character.Parent == nil
	return nil
end

local function clearEquipment(character: Model)
	for _, name in { EquipmentService.RifleName, EquipmentService.ArmName } do
		local old = character:FindFirstChild(name)
		if old then
			old:Destroy()
		end
	end
end

local function equip(player: Player, character: Model)
	local humanoid = character:WaitForChild("Humanoid", PART_WAIT)
	if not humanoid or not humanoid:IsA("Humanoid") then
		return
	end
	local torso = findPart(character, { "UpperTorso", "Torso" }, PART_WAIT)
	local hand = findPart(character, { "RightHand", "Right Arm" }, PART_WAIT)
	if not torso or not hand or player.Character ~= character or character.Parent == nil then
		return
	end
	if humanoid.Health <= 0 then
		return
	end
	clearEquipment(character)

	-- Rifle: grip in the right hand, barrel along the character's forward (hip carry until Build 02
	-- adds arm poses). R6 arms are 2 studs long, so the hold point sits near the bottom of the arm.
	local rifle = RifleModel.Build(RIFLE_SCALE_3P)
	rifle.Name = EquipmentService.RifleName
	local grip = rifle.PrimaryPart :: BasePart
	local gripAtt = grip:FindFirstChild(WeaponTuning.GripAttachmentName) :: Attachment
	local rifleWeld = Instance.new("Weld")
	rifleWeld.Name = "KartonRifleWeld"
	rifleWeld.Part0 = hand
	rifleWeld.Part1 = grip
	rifleWeld.C0 = if hand.Name == "RightHand" then CFrame.new(0, -0.05, 0) else CFrame.new(0, -0.85, 0)
	rifleWeld.C1 = gripAtt.CFrame
	rifleWeld.Parent = grip
	rifle.Parent = character

	-- Arm: mount plate flat on the upper back, left of the spine (it swings over the left shoulder).
	local arm = ShoulderArmModel.Build(ARM_SCALE_3P)
	arm.Name = EquipmentService.ArmName
	local mount = arm.PrimaryPart :: BasePart
	local armWeld = Instance.new("Weld")
	armWeld.Name = "KartonArmWeld"
	armWeld.Part0 = torso
	armWeld.Part1 = mount
	local size = torso.Size
	local up = if torso.Name == "UpperTorso" then size.Y * 0.12 else size.Y * 0.28
	armWeld.C0 = CFrame.new(-size.X * 0.2, up, size.Z / 2 + mount.Size.Z / 2)
	armWeld.Parent = mount
	arm.Parent = character

	humanoid.Died:Once(function()
		clearEquipment(character)
	end)
end

local function watch(player: Player)
	player.CharacterAdded:Connect(function(character)
		equip(player, character)
	end)
	if player.Character then
		task.spawn(equip, player, player.Character)
	end
end

function EquipmentService.Start()
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
end

return EquipmentService
