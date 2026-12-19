--!strict
--[[
	MatchHudController (owner: karton-presentation)

	Compact top banner (phase, mode, round, time) and a short, playful round transition.
	Presentation only: match authority stays on the server (karton-match). This module never pauses
	input, never shows a waiting screen and never blocks the center of the screen.

	The one listener of Net "MatchState". Other client modules read it through here so a late joiner's
	first (queued) MatchState reaches everyone:
	  MatchHudController.StateChanged: Signal<(phase: string, extra: { [string]: any })>
	  MatchHudController.GetState(): (string?, { [string]: any })   -- nil phase until the first message

	Payload (karton-match): (phase: "Practice"|"Intermission"|"Starting"|"InProgress"|"Ending",
	  extra { Duration?, Mode?, Round?, Scores? = {[userIdString] = kills}, Winner? }).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local GameModes = require(Shared.Config.GameModes)
local Signal = require(Shared.Util.Signal)

-- TEMP presentation values (Build 01). Provisional; copy text is placeholder humor, easy to replace.
local TUNING = {
	PracticeHintTime = 4, -- TEMP seconds the practice hint stays up
	TransitionMax = 1.8, -- TEMP seconds; the round card never lasts longer (or longer than the phase)
	StartQuips = { "Stretch those shoulders", "Grapple responsibly", "Try not to land" }, -- TEMP
	EndQuips = { "Gravity remains undefeated", "Physics filed a complaint", "Next one's faster" }, -- TEMP
}

local PHASE_LABEL: { [string]: string } = {
	Practice = "PRACTICE",
	Intermission = "BREATHER",
	Starting = "GET READY",
	InProgress = "LIVE",
	Ending = "ROUND OVER",
}

local MatchHudController = {
	Priority = 20,
	StateChanged = Signal.new() :: Signal.Signal<string, { [string]: any }>,
}

local player = Players.LocalPlayer

local currentPhase: string? = nil
local currentExtra: { [string]: any } = {}
local phaseEndsAt = 0
local hintUntil = 0
local transitionToken = 0

local gui: ScreenGui
local uiScale: UIScale
local banner: Frame
local phaseChip: TextLabel
local infoLabel: TextLabel
local hintLabel: TextLabel
local card: Frame
local cardTitle: TextLabel
local cardSub: TextLabel

local function label(parent: Instance, name: string, font: Enum.Font): TextLabel
	local l = Instance.new("TextLabel")
	l.Name = name
	l.BackgroundTransparency = 1
	l.TextColor3 = Color3.new(1, 1, 1)
	l.Font = font
	l.TextScaled = true
	l.Active = false
	l.Parent = parent
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 1.5
	stroke.Color = Color3.new(0, 0, 0)
	stroke.Transparency = 0.3
	stroke.Parent = l
	return l
end

local function build()
	gui = Instance.new("ScreenGui")
	gui.Name = "KartonMatchHud"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	pcall(function() -- full viewport, same space as the camera (older clients may lack ScreenInsets)
		(gui :: any).ScreenInsets = Enum.ScreenInsets.None
	end)
	gui.DisplayOrder = 5
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	-- Everything hangs off a top-center root that scales with viewport height (works on 16:9 to 32:9).
	local rootFrame = Instance.new("Frame")
	rootFrame.Name = "Root"
	rootFrame.BackgroundTransparency = 1
	rootFrame.AnchorPoint = Vector2.new(0.5, 0)
	rootFrame.Position = UDim2.new(0.5, 0, 0, 0)
	rootFrame.Size = UDim2.fromOffset(900, 400)
	rootFrame.Parent = gui
	uiScale = Instance.new("UIScale")
	uiScale.Parent = rootFrame

	banner = Instance.new("Frame")
	banner.Name = "Banner"
	banner.AnchorPoint = Vector2.new(0.5, 0)
	banner.Position = UDim2.new(0.5, 0, 0, 10)
	banner.Size = UDim2.fromOffset(380, 30)
	banner.BackgroundColor3 = Color3.fromRGB(18, 18, 26)
	banner.BackgroundTransparency = 0.35
	banner.Parent = rootFrame
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = banner

	-- Phase chip: a white-outlined box with a word (shape + text, not color alone).
	phaseChip = label(banner, "Phase", Enum.Font.GothamBlack)
	phaseChip.AnchorPoint = Vector2.new(0, 0.5)
	phaseChip.Position = UDim2.new(0, 4, 0.5, 0)
	phaseChip.Size = UDim2.new(0, 110, 1, -8)
	phaseChip.BackgroundTransparency = 0.2
	phaseChip.BackgroundColor3 = Color3.fromRGB(40, 40, 52)
	local chipStroke = Instance.new("UIStroke")
	chipStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	chipStroke.Color = Color3.new(1, 1, 1)
	chipStroke.Thickness = 1
	chipStroke.Parent = phaseChip
	local chipPad = Instance.new("UIPadding")
	chipPad.PaddingLeft = UDim.new(0, 4)
	chipPad.PaddingRight = UDim.new(0, 4)
	chipPad.PaddingTop = UDim.new(0, 2)
	chipPad.PaddingBottom = UDim.new(0, 2)
	chipPad.Parent = phaseChip

	infoLabel = label(banner, "Info", Enum.Font.GothamBold)
	infoLabel.Position = UDim2.new(0, 122, 0, 4)
	infoLabel.Size = UDim2.new(1, -130, 1, -8)
	infoLabel.TextXAlignment = Enum.TextXAlignment.Left

	hintLabel = label(rootFrame, "Hint", Enum.Font.GothamBold)
	hintLabel.AnchorPoint = Vector2.new(0.5, 0)
	hintLabel.Position = UDim2.new(0.5, 0, 0, 46)
	hintLabel.Size = UDim2.fromOffset(420, 22)
	hintLabel.Visible = false

	-- Round transition card: upper third, well above the reticle, ignores input.
	card = Instance.new("Frame")
	card.Name = "RoundCard"
	card.AnchorPoint = Vector2.new(0.5, 0)
	card.Position = UDim2.new(0.5, 0, 0, 120)
	card.Size = UDim2.fromOffset(620, 90)
	card.BackgroundTransparency = 1
	card.Visible = false
	card.Parent = rootFrame
	cardTitle = label(card, "Title", Enum.Font.GothamBlack)
	cardTitle.Size = UDim2.new(1, 0, 0, 56)
	cardSub = label(card, "Sub", Enum.Font.GothamBold)
	cardSub.Position = UDim2.new(0, 0, 0, 60)
	cardSub.Size = UDim2.new(1, 0, 0, 26)
	cardSub.TextColor3 = Color3.fromRGB(230, 230, 230)

	gui.Parent = player:WaitForChild("PlayerGui")
end

local function updateScale()
	local cam = Workspace.CurrentCamera
	if not cam then
		return
	end
	local vh = cam.ViewportSize.Y
	uiScale.Scale = math.clamp(vh / 1080, 0.7, 1.6)
end

local function modeName(extra: { [string]: any }): string?
	local mode = extra.Mode
	if type(mode) ~= "string" then
		return nil
	end
	local def = GameModes[mode]
	return if def then def.DisplayName else mode
end

-- Winner may arrive as a Player, a userId (number or string) or a display string.
local function winnerName(winner: any): string?
	if typeof(winner) == "Instance" and winner:IsA("Player") then
		return winner.DisplayName
	end
	local id = tonumber(winner)
	if id then
		local p = Players:GetPlayerByUserId(id)
		return if p then p.DisplayName else nil
	end
	if type(winner) == "string" and winner ~= "" then
		return winner
	end
	return nil
end

local function formatTime(seconds: number): string
	local s = math.max(0, math.ceil(seconds))
	return string.format("%d:%02d", s // 60, s % 60)
end

local function refreshBanner()
	local phase = currentPhase
	if not phase then
		phaseChip.Text = "KARTON"
		infoLabel.Text = "connecting"
		return
	end
	phaseChip.Text = PHASE_LABEL[phase] or string.upper(phase)
	local parts = {}
	local name = modeName(currentExtra)
	if phase == "Practice" then
		table.insert(parts, "Solo warm-up")
	elseif name then
		table.insert(parts, name)
	end
	if type(currentExtra.Round) == "number" and phase ~= "Practice" then
		table.insert(parts, `R{currentExtra.Round}`)
	end
	local remaining = phaseEndsAt - os.clock()
	if phaseEndsAt > 0 and remaining > 0 then
		table.insert(parts, formatTime(remaining))
	end
	infoLabel.Text = table.concat(parts, "  |  ")
	hintLabel.Visible = os.clock() < hintUntil
end

local function pick(list: { string }): string
	return list[math.random(1, #list)]
end

local function showCard(title: string, sub: string, color: Color3, duration: number)
	transitionToken += 1
	local token = transitionToken
	cardTitle.Text = title
	cardTitle.TextColor3 = color
	cardSub.Text = sub
	card.Visible = true
	card.Position = UDim2.new(0.5, 0, 0, 100)
	cardTitle.TextTransparency = 0
	cardSub.TextTransparency = 0
	-- Quick pop in, hold, slide away. Pure presentation; never touches input.
	TweenService:Create(card, TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Position = UDim2.new(0.5, 0, 0, 120),
	}):Play()
	task.delay(math.max(0.2, duration - 0.25), function()
		if token ~= transitionToken then
			return
		end
		local info = TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		TweenService:Create(cardTitle, info, { TextTransparency = 1 }):Play()
		TweenService:Create(cardSub, info, { TextTransparency = 1 }):Play()
		task.delay(0.26, function()
			if token == transitionToken then
				card.Visible = false
			end
		end)
	end)
end

local function hideCard()
	transitionToken += 1
	card.Visible = false
end

local function onMatchState(phase: unknown, extra: unknown)
	if type(phase) ~= "string" then
		return
	end
	local data: { [string]: any } = if type(extra) == "table" then extra :: any else {}
	local previous = currentPhase
	currentPhase = phase
	currentExtra = data
	local duration = if type(data.Duration) == "number" then data.Duration else 0
	phaseEndsAt = if duration > 0 then os.clock() + duration else 0
	local cardTime = math.min(TUNING.TransitionMax, if duration > 0 then duration else TUNING.TransitionMax)

	if phase ~= previous then
		if phase == "Practice" then
			hideCard()
			hintLabel.Text = "PRACTICE — shoot the orange target"
			hintUntil = os.clock() + TUNING.PracticeHintTime
		elseif phase == "Starting" then
			hintUntil = 0
			local round = if type(data.Round) == "number" then `ROUND {data.Round}` else "NEW ROUND"
			local name = modeName(data)
			local sub = if name then `{name}  |  {pick(TUNING.StartQuips)}` else pick(TUNING.StartQuips)
			showCard(`{round}  >>`, sub, Color3.new(1, 1, 1), cardTime)
		elseif phase == "Ending" then
			hintUntil = 0
			local winner = winnerName(data.Winner)
			local title = if winner then `{string.upper(winner)} TAKES IT` else "ROUND OVER"
			if winner and winner == player.DisplayName then
				title = "YOU TAKE IT"
			end
			showCard(title, pick(TUNING.EndQuips), Color3.fromRGB(255, 235, 120), cardTime)
		elseif phase == "InProgress" then
			hintUntil = 0
			-- Late join straight into a live round: no card, just the banner.
		end
	end

	refreshBanner()
	MatchHudController.StateChanged:Fire(phase, data)
end

function MatchHudController.GetState(): (string?, { [string]: any })
	return currentPhase, currentExtra
end

function MatchHudController.Start()
	build()
	updateScale()
	local cam = Workspace.CurrentCamera
	if cam then
		cam:GetPropertyChangedSignal("ViewportSize"):Connect(updateScale)
	end
	refreshBanner()

	Net.Event("MatchState").OnClientEvent:Connect(onMatchState)

	Net.Event("MatchEvent").OnClientEvent:Connect(function(eventId: unknown, duration: unknown)
		-- Events arrive in a later build; keep a trace for now.
		print(`[Karton] Event started: {tostring(eventId)} ({tostring(duration)}s)`)
	end)

	while true do
		refreshBanner()
		task.wait(0.2)
	end
end

return MatchHudController
