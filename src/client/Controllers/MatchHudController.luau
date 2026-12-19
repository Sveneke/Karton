--!strict
--[[
	MatchHudController

	Placeholder HUD: shows the current match phase and countdown at the top of the screen,
	and announces random match events. Real UI design is TODO.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local GameModes = require(Shared.Config.GameModes)

local MatchHudController = {}

local label: TextLabel
local phaseEndsAt = 0
local phaseText = "Waiting for server"

local function build()
	local gui = Instance.new("ScreenGui")
	gui.Name = "KartonMatchHud"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true

	local text = Instance.new("TextLabel")
	text.Name = "Phase"
	text.AnchorPoint = Vector2.new(0.5, 0)
	text.Position = UDim2.new(0.5, 0, 0, 8)
	text.Size = UDim2.new(0, 420, 0, 36)
	text.BackgroundTransparency = 0.4
	text.BackgroundColor3 = Color3.fromRGB(20, 20, 30)
	text.TextColor3 = Color3.new(1, 1, 1)
	text.Font = Enum.Font.GothamBlack
	text.TextScaled = true
	text.Text = phaseText
	text.Parent = gui

	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	label = text
end

function MatchHudController.Start()
	build()

	Net.Event("MatchState").OnClientEvent:Connect(function(phase: string, extra: { [string]: any }?)
		local modeName = ""
		if extra and extra.Mode and GameModes[extra.Mode] then
			modeName = ` | {GameModes[extra.Mode].DisplayName}`
		end
		phaseText = `{phase}{modeName}`
		phaseEndsAt = os.clock() + ((extra and extra.Duration) or 0)
	end)

	Net.Event("MatchEvent").OnClientEvent:Connect(function(eventId: string, duration: number)
		print(`[Karton] Event started: {eventId} ({duration}s)`)
	end)

	while true do
		local remaining = math.max(0, math.ceil(phaseEndsAt - os.clock()))
		label.Text = if remaining > 0 then `{phaseText} | {remaining}` else phaseText
		task.wait(0.2)
	end
end

return MatchHudController
