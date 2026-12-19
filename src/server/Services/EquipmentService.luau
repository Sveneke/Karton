--!strict
--[[
	EquipmentService (owner: karton-characters)

	Gives every character its third-person cosmetic equipment, whoever loads the character
	(MatchService:LoadCharacter or default spawning):
	  - "KartonRifle3P": RifleModel on a Motor6D "KartonRifleMotor" (Part0 UpperTorso, Part1 Grip) in a
	    shouldered aim position in front of the right chest. Every client poses it (aim pitch, recoil,
	    reload) through Motor6D.Transform and bends both arms onto it with IK
	    (client/Controllers/CharacterPoseController). Without that controller the rifle still sits in
	    the aim position, just with the default arm swing. R6 fallback: welded to the Right Arm.
	    The muzzle sits at MUZZLE_FROM_HEAD from the rest Head, close to WeaponTuning.ServerMuzzleOffset
	    (the server's firing geometry), so the visible muzzle and the server's wall check roughly agree.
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
	RifleMotorName = "KartonRifleMotor", -- Motor6D under the rifle's Grip; client poses its Transform
	ArmName = "KartonArm3P",
}

-- TEMP look values.
local RIFLE_SCALE_3P = 0.65
-- Third-person muzzle relative to the rest Head (right, down, forward), torso-aligned. TEMP.
-- WeaponTuning.ServerMuzzleOffset is (0.3, 0.55, 1.75). A shouldered rifle on the thin body cannot sit
-- 0.9 right of the head: the left hand could not reach the handguard (R15 arm ~1.45 studs). This is
-- ~0.65 studs off the server point; proposal to the lead: set ServerMuzzleOffset to this value.
local MUZZLE_FROM_HEAD = Vector3.new(0.3, 0.55, 1.75)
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

	local rifle = RifleModel.Build(RIFLE_SCALE_3P)
	rifle.Name = EquipmentService.RifleName
	local grip = rifle.PrimaryPart :: BasePart
	local gripAtt = grip:FindFirstChild(WeaponTuning.GripAttachmentName) :: Attachment
	local muzzleAtt = grip:FindFirstChild(WeaponTuning.MuzzleAttachmentName) :: Attachment
	local head = character:FindFirstChild("Head")
	local neckInst = if head then head:FindFirstChild("Neck") else nil
	local neck: Motor6D? = nil
	if neckInst and neckInst:IsA("Motor6D") and (neckInst :: Motor6D).Part0 == torso then
		neck = neckInst :: Motor6D
	end
	local rifleMotor: Motor6D? = nil
	if torso.Name == "UpperTorso" and neck then
		local m = Instance.new("Motor6D")
		m.Name = EquipmentService.RifleMotorName
		m.Part0 = torso
		m.Part1 = grip
		m.C1 = gripAtt.CFrame
		m.Parent = grip
		rifleMotor = m
	else
		-- R6 / unexpected rig: hand carry as in Build 01.
		local rifleWeld = Instance.new("Weld")
		rifleWeld.Name = "KartonRifleWeld"
		rifleWeld.Part0 = hand
		rifleWeld.Part1 = grip
		rifleWeld.C0 = if hand.Name == "RightHand" then CFrame.new(0, -0.05, 0) else CFrame.new(0, -0.85, 0)
		rifleWeld.C1 = gripAtt.CFrame
		rifleWeld.Parent = grip
	end
	rifle.Parent = character

	-- Arm: mount plate flat on the upper back, left of the spine (it swings over the left shoulder).
	local arm = ShoulderArmModel.Build(ARM_SCALE_3P)
	arm.Name = EquipmentService.ArmName
	local mount = arm.PrimaryPart :: BasePart
	local armWeld = Instance.new("Weld")
	armWeld.Name = "KartonArmWeld"
	armWeld.Part0 = torso
	armWeld.Part1 = mount
	armWeld.Parent = mount
	arm.Parent = character

	-- Placement depends on the scaled torso and neck; redo it if the rig is rescaled after spawn.
	local function place()
		if rifleMotor and neck then
			-- Shouldered aim: rifle frame (origin = grip hold point) aligned with the torso, placed so
			-- the muzzle lands at MUZZLE_FROM_HEAD from the rest head. Torso space: -Z forward, +Y up.
			local headRest = neck.C0 * neck.C1:Inverse()
			local muzzleInRifle = gripAtt.CFrame:Inverse() * muzzleAtt.CFrame
			local muzzleWanted = headRest.Position
				+ Vector3.new(MUZZLE_FROM_HEAD.X, -MUZZLE_FROM_HEAD.Y, -MUZZLE_FROM_HEAD.Z)
			rifleMotor.C0 = CFrame.new(muzzleWanted - muzzleInRifle.Position)
		end
		local size = torso.Size
		local up = if torso.Name == "UpperTorso" then size.Y * 0.12 else size.Y * 0.28
		armWeld.C0 = CFrame.new(-size.X * 0.2, up, size.Z / 2 + mount.Size.Z / 2)
	end
	place()
	local conns: { RBXScriptConnection } = {}
	table.insert(conns, torso:GetPropertyChangedSignal("Size"):Connect(place))
	if neck then
		table.insert(conns, neck:GetPropertyChangedSignal("C0"):Connect(place))
		table.insert(conns, neck:GetPropertyChangedSignal("C1"):Connect(place))
	end
	local function disconnectAll()
		for _, c in conns do
			c:Disconnect()
		end
		table.clear(conns)
	end
	table.insert(
		conns,
		rifle.AncestryChanged:Connect(function(_, parent)
			if parent == nil then
				disconnectAll()
			end
		end)
	)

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
