--!strict
--[[
	MovementController

	Client-side movement: sprint, slide, jump, wallrun and grapple. Movement is client-driven
	for responsiveness; the server will sanity-check it via the MovementState remote.
	Tuning in Shared.Config.Movement.

	Status: sprint (hold Left Shift) is implemented as a first sync test. Slide, wallrun and
	grapple are TODO.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Movement = require(Shared.Config.Movement)

local MovementController = {
	Priority = 10,
	IsSprinting = false,
}

local player = Players.LocalPlayer
local humanoid: Humanoid? = nil

local function applySpeed()
	if humanoid then
		humanoid.WalkSpeed = if MovementController.IsSprinting
			then Movement.SprintSpeed
			else Movement.WalkSpeed
	end
end

local function onCharacter(character: Model)
	humanoid = character:WaitForChild("Humanoid") :: Humanoid
	MovementController.IsSprinting = false
	applySpeed()
end

function MovementController.Start()
	if player.Character then
		onCharacter(player.Character)
	end
	player.CharacterAdded:Connect(onCharacter)

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then
			return
		end
		if input.KeyCode == Enum.KeyCode.LeftShift then
			MovementController.IsSprinting = true
			applySpeed()
		end
		-- TODO: slide (LeftControl / C), grapple (E or Q), wallrun detection while airborne.
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input.KeyCode == Enum.KeyCode.LeftShift then
			MovementController.IsSprinting = false
			applySpeed()
		end
	end)
end

return MovementController
