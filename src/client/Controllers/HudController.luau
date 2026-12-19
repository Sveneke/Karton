--!strict
--[[
	HudController (owner: karton-presentation)

	Compact first-person combat HUD for PC (16:9 through 32:9):
	  - reticle at the exact viewport center (matches CameraController.GetAimRay)
	  - confirmed hit marker (hit / headshot / kill / headshot kill: shape + text, not color alone)
	  - ammo and reload state, grapple readiness and an in-world bracket on the anchor Q would hit
	  - own kills and the leader (from MatchState Scores), competitive cash and separate practice money
	  - itemized reward cards (RewardPopup): lines slide/pop in one by one (amount right-aligned, the
	    multiplier as a big "xN"), the trickshot line (RewardHighlightIds) is a filled bar with a ">>" tag,
	    the total counts up next to its display-only math ("$300 x2"), then the config Title stamps in.
	    Cards stack and queue; none is ever dropped (busy queue = faster reveal and shorter stay).
	    Placed relative to the reticle, so the card sits the same on 16:9 and 32:9.
	  - a small elimination feed (EliminationFeed)

	Built once in Start (ResetOnSpawn = false, IgnoreGuiInset = true) and never rebuilt on respawn.
	Colors: light blue = you / friendly, orange = opponent, never used for anything else.
	No asset ids: every shape is a Frame.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Teams = require(Shared.Config.Teams)
local Movement = require(Shared.Config.Movement)

-- TEMP presentation values (Build 01). Provisional; tune after playtesting.
local TUNING = {
	RewardCardTime = 3.2, -- TEMP seconds a reward card stays after it finishes revealing
	RewardCardTimeBusy = 1.6, -- TEMP shorter stay while more cards are waiting
	RewardMaxVisible = 3, -- cards on screen at once; the rest wait in a queue (never dropped)
	RewardLineDelay = 0.09, -- TEMP seconds between revealed lines (x0.6 while more cards wait)
	RewardLinePop = 0.14, -- TEMP seconds a line takes to slide/fade in
	RewardHighlightPop = 1.35, -- TEMP start scale of the trickshot line pop (others 1.15)
	RewardCountTime = 0.35, -- TEMP seconds the total counts up
	RewardStampFrom = 2.2, -- TEMP start scale of the title stamp
	RewardStampTime = 0.28, -- TEMP seconds of the stamp pop
	RewardSlide = 18, -- px a line slides in from the left
	RewardCardWidth = 340,
	-- Line ids (prefix match) drawn as the highlight bar. Only presentation; reward math is untouched.
	RewardHighlightIds = { "GrappleRelease" },
	FeedTime = 4.5, -- TEMP
	FeedMax = 4,
	HitTime = 0.22, -- TEMP
	KillTime = 0.45, -- TEMP
	SafeAspect = 16 / 9, -- side HUD lives inside a centered region this wide (keeps it near the eye on ultrawide)
}

local COLORS = {
	White = Color3.new(1, 1, 1),
	Outline = Color3.new(0, 0, 0),
	Dim = Color3.fromRGB(170, 170, 180),
	Panel = Color3.fromRGB(16, 16, 24),
	Friendly = Teams.Friendly.Color, -- light blue: you / allies only
	Opponent = Teams.Opponent.Color, -- orange: opponents only
	Ready = Color3.fromRGB(120, 255, 160),
	Pull = Color3.fromRGB(255, 240, 120),
	Money = Color3.fromRGB(255, 232, 96),
	Head = Color3.fromRGB(255, 225, 60),
	Kill = Color3.fromRGB(255, 60, 60),
	Warn = Color3.fromRGB(255, 220, 80),
}

local HUD_STEP = "KartonHud"

local HudController = {
	Priority = 40,
	Tuning = TUNING,
}

local player = Players.LocalPlayer
local MovementController: any = nil
local WeaponController: any = nil
local MatchHudController: any = nil
local AudioController: any = nil

local gui: ScreenGui
local safe: Frame
local safeScale: UIScale
local centerScale: UIScale

-- widgets
local hitTicks: { Frame } = {}
local hitDiamond: Frame
local hitText: TextLabel
local hitToken = 0
local ammoLabel: TextLabel
local ammoStatus: TextLabel
local ammoBarFill: Frame
local grappleStatus: TextLabel
local grappleBox: Frame
local grappleBarFill: Frame
local bracket: Frame
local bracketParts: { Frame } = {}
local bracketKey: TextLabel
local scoreLabel: TextLabel
local cashLabel: TextLabel
local practiceLabel: TextLabel
local feedList: Frame
local rewardList: Frame

-- state
local phase: string? = nil
local cash = 0
local practiceCash = 0
local seenPractice = false
local rewardQueue: { { [string]: any } } = {}
local rewardActive = 0
local rewardOrder = 0
local feedOrder = 0

------------------------------------------------------------------------------------------------------
-- UI helpers

local function stroke(parent: Instance, thickness: number, transparency: number, border: boolean?)
	local s = Instance.new("UIStroke")
	s.Color = COLORS.Outline
	s.Thickness = thickness
	s.Transparency = transparency
	if border then
		s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	end
	s.Parent = parent
	return s
end

local function box(parent: Instance, name: string, size: UDim2, pos: UDim2, color: Color3): Frame
	local f = Instance.new("Frame")
	f.Name = name
	f.AnchorPoint = Vector2.new(0.5, 0.5)
	f.Size = size
	f.Position = pos
	f.BackgroundColor3 = color
	f.BorderSizePixel = 0
	f.Active = false
	f.Parent = parent
	return f
end

local function text(parent: Instance, name: string, font: Enum.Font, size: number): TextLabel
	local l = Instance.new("TextLabel")
	l.Name = name
	l.BackgroundTransparency = 1
	l.Font = font
	l.TextSize = size
	l.TextColor3 = COLORS.White
	l.Active = false
	l.Parent = parent
	stroke(l, 1.5, 0.25)
	return l
end

local function panel(parent: Instance, name: string): Frame
	local f = Instance.new("Frame")
	f.Name = name
	f.BackgroundColor3 = COLORS.Panel
	f.BackgroundTransparency = 0.45
	f.BorderSizePixel = 0
	f.Parent = parent
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 6)
	c.Parent = f
	return f
end

local function fmtNumber(n: number): string
	if n == math.floor(n) then
		return string.format("%d", n)
	end
	return string.format("%g", n)
end

------------------------------------------------------------------------------------------------------
-- Build

local function buildCenter(parent: Instance)
	-- Exact viewport center. IgnoreGuiInset = true makes GUI coordinates equal viewport coordinates,
	-- the same space as Camera:ViewportPointToRay, so the reticle and the aim ray agree on any aspect.
	local center = Instance.new("Frame")
	center.Name = "Center"
	center.AnchorPoint = Vector2.new(0.5, 0.5)
	center.Position = UDim2.fromScale(0.5, 0.5)
	center.Size = UDim2.fromOffset(200, 200)
	center.BackgroundTransparency = 1
	center.Parent = parent
	centerScale = Instance.new("UIScale")
	centerScale.Parent = center

	local mid = UDim2.fromScale(0.5, 0.5)
	-- Reticle: 2 px dot + four short lines, white with a dark outline (reads on bright and dark).
	local dot = box(center, "Dot", UDim2.fromOffset(2, 2), mid, COLORS.White)
	stroke(dot, 1, 0.35, true)
	local gap, len = 6, 7
	for i, v in { Vector2.new(0, -1), Vector2.new(0, 1), Vector2.new(-1, 0), Vector2.new(1, 0) } do
		local horizontal = v.X ~= 0
		local size = if horizontal then UDim2.fromOffset(len, 2) else UDim2.fromOffset(2, len)
		local off = gap + len / 2
		local line = box(center, `Line{i}`, size, UDim2.new(0.5, v.X * off, 0.5, v.Y * off), COLORS.White)
		stroke(line, 1, 0.35, true)
	end

	-- Hit marker: four diagonal ticks. Kill = longer, thicker, red; headshot adds a diamond above.
	for i, v in { Vector2.new(-1, -1), Vector2.new(1, -1), Vector2.new(-1, 1), Vector2.new(1, 1) } do
		local tick = box(center, `HitTick{i}`, UDim2.fromOffset(2, 8), mid, COLORS.White)
		tick.Rotation = if v.X * v.Y > 0 then -45 else 45
		tick.Visible = false
		tick:SetAttribute("DirX", v.X)
		tick:SetAttribute("DirY", v.Y)
		stroke(tick, 1, 0.3, true)
		table.insert(hitTicks, tick)
	end
	hitDiamond = box(center, "HeadDiamond", UDim2.fromOffset(7, 7), UDim2.new(0.5, 0, 0.5, -28), COLORS.Head)
	hitDiamond.Rotation = 45
	hitDiamond.Visible = false
	stroke(hitDiamond, 1, 0.2, true)
	hitText = text(center, "HitText", Enum.Font.GothamBlack, 14)
	hitText.AnchorPoint = Vector2.new(0.5, 0)
	hitText.Position = UDim2.new(0.5, 0, 0.5, 26)
	hitText.Size = UDim2.fromOffset(200, 16)
	hitText.Visible = false

	-- Reward cards: below-right of the reticle, clear of the aim line.
	rewardList = Instance.new("Frame")
	rewardList.Name = "Rewards"
	rewardList.BackgroundTransparency = 1
	rewardList.AnchorPoint = Vector2.new(0, 0)
	rewardList.Position = UDim2.new(0.5, 70, 0.5, 60)
	rewardList.Size = UDim2.fromOffset(TUNING.RewardCardWidth, 400)
	rewardList.Parent = parent
	local rewardListScale = Instance.new("UIScale")
	rewardListScale.Name = "Scale"
	rewardListScale.Parent = rewardList
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 6)
	layout.Parent = rewardList
end

local function buildBracket(parent: Instance)
	-- In-world marker on the grapple anchor: four corner brackets + a "Q" key cap.
	bracket = Instance.new("Frame")
	bracket.Name = "GrappleBracket"
	bracket.AnchorPoint = Vector2.new(0.5, 0.5)
	bracket.Size = UDim2.fromOffset(34, 34)
	bracket.BackgroundTransparency = 1
	bracket.Visible = false
	bracket.Parent = parent
	local arm = 9
	for i, c in { Vector2.new(0, 0), Vector2.new(1, 0), Vector2.new(0, 1), Vector2.new(1, 1) } do
		local h = Instance.new("Frame")
		h.Name = `H{i}`
		h.AnchorPoint = c
		h.Position = UDim2.fromScale(c.X, c.Y)
		h.Size = UDim2.fromOffset(arm, 2)
		h.BorderSizePixel = 0
		h.BackgroundColor3 = COLORS.White
		h.Parent = bracket
		stroke(h, 1, 0.3, true)
		local v = h:Clone()
		v.Name = `V{i}`
		v.Size = UDim2.fromOffset(2, arm)
		v.Parent = bracket
		table.insert(bracketParts, h)
		table.insert(bracketParts, v)
	end
	bracketKey = text(bracket, "Key", Enum.Font.GothamBlack, 12)
	bracketKey.AnchorPoint = Vector2.new(0.5, 0)
	bracketKey.Position = UDim2.new(0.5, 0, 1, 3)
	bracketKey.Size = UDim2.fromOffset(80, 14)
	bracketKey.Text = "Q"
end

local function buildSafe(parent: Instance)
	safe = Instance.new("Frame")
	safe.Name = "Safe"
	safe.AnchorPoint = Vector2.new(0.5, 0.5)
	safe.Position = UDim2.fromScale(0.5, 0.5)
	safe.BackgroundTransparency = 1
	safe.Parent = parent
	safeScale = Instance.new("UIScale")
	safeScale.Parent = safe

	-- Ammo: bottom right of the safe area.
	local ammo = panel(safe, "Ammo")
	ammo.AnchorPoint = Vector2.new(1, 1)
	ammo.Position = UDim2.new(1, -24, 1, -24)
	ammo.Size = UDim2.fromOffset(170, 66)
	ammoLabel = text(ammo, "Count", Enum.Font.GothamBlack, 30)
	ammoLabel.Position = UDim2.fromOffset(10, 4)
	ammoLabel.Size = UDim2.new(1, -20, 0, 34)
	ammoLabel.TextXAlignment = Enum.TextXAlignment.Right
	ammoLabel.Text = "-- / --"
	ammoStatus = text(ammo, "Status", Enum.Font.GothamBold, 13)
	ammoStatus.Position = UDim2.fromOffset(10, 38)
	ammoStatus.Size = UDim2.new(1, -20, 0, 14)
	ammoStatus.TextXAlignment = Enum.TextXAlignment.Right
	ammoStatus.Text = "RIFLE"
	local barBack = Instance.new("Frame")
	barBack.Name = "Bar"
	barBack.Position = UDim2.new(0, 10, 1, -9)
	barBack.Size = UDim2.new(1, -20, 0, 3)
	barBack.BackgroundColor3 = Color3.fromRGB(60, 60, 70)
	barBack.BorderSizePixel = 0
	barBack.Parent = ammo
	ammoBarFill = Instance.new("Frame")
	ammoBarFill.Name = "Fill"
	ammoBarFill.AnchorPoint = Vector2.new(1, 0)
	ammoBarFill.Position = UDim2.fromScale(1, 0)
	ammoBarFill.Size = UDim2.fromScale(1, 1)
	ammoBarFill.BackgroundColor3 = COLORS.White
	ammoBarFill.BorderSizePixel = 0
	ammoBarFill.Parent = barBack

	-- Grapple: bottom left of the safe area.
	local grapple = panel(safe, "Grapple")
	grapple.AnchorPoint = Vector2.new(0, 1)
	grapple.Position = UDim2.new(0, 24, 1, -24)
	grapple.Size = UDim2.fromOffset(210, 66)
	grappleBox = Instance.new("Frame")
	grappleBox.Name = "StateBox"
	grappleBox.Position = UDim2.fromOffset(10, 10)
	grappleBox.Size = UDim2.fromOffset(14, 14)
	grappleBox.BorderSizePixel = 0
	grappleBox.BackgroundColor3 = COLORS.Ready
	grappleBox.Parent = grapple
	local boxStroke = Instance.new("UIStroke")
	boxStroke.Name = "Edge"
	boxStroke.Color = COLORS.White
	boxStroke.Thickness = 2
	boxStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	boxStroke.Parent = grappleBox
	local title = text(grapple, "Title", Enum.Font.GothamBlack, 14)
	title.Position = UDim2.fromOffset(32, 8)
	title.Size = UDim2.new(1, -42, 0, 18)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Text = "GRAPPLE  [Q / RMB]"
	grappleStatus = text(grapple, "Status", Enum.Font.GothamBold, 14)
	grappleStatus.Position = UDim2.fromOffset(10, 32)
	grappleStatus.Size = UDim2.new(1, -20, 0, 16)
	grappleStatus.TextXAlignment = Enum.TextXAlignment.Left
	local gBack = Instance.new("Frame")
	gBack.Name = "Bar"
	gBack.Position = UDim2.new(0, 10, 1, -9)
	gBack.Size = UDim2.new(1, -20, 0, 3)
	gBack.BackgroundColor3 = Color3.fromRGB(60, 60, 70)
	gBack.BorderSizePixel = 0
	gBack.Parent = grapple
	grappleBarFill = Instance.new("Frame")
	grappleBarFill.Name = "Fill"
	grappleBarFill.Size = UDim2.fromScale(1, 1)
	grappleBarFill.BorderSizePixel = 0
	grappleBarFill.BackgroundColor3 = COLORS.Ready
	grappleBarFill.Parent = gBack

	-- Score and money: top right of the safe area (the match banner owns top center).
	local score = panel(safe, "Score")
	score.AnchorPoint = Vector2.new(1, 0)
	score.Position = UDim2.new(1, -24, 0, 12)
	score.Size = UDim2.fromOffset(230, 70)
	scoreLabel = text(score, "Kills", Enum.Font.GothamBold, 14)
	scoreLabel.Position = UDim2.fromOffset(10, 6)
	scoreLabel.Size = UDim2.new(1, -20, 0, 18)
	scoreLabel.TextXAlignment = Enum.TextXAlignment.Right
	cashLabel = text(score, "Cash", Enum.Font.GothamBlack, 20)
	cashLabel.Position = UDim2.fromOffset(10, 25)
	cashLabel.Size = UDim2.new(1, -20, 0, 22)
	cashLabel.TextXAlignment = Enum.TextXAlignment.Right
	cashLabel.TextColor3 = COLORS.Money
	practiceLabel = text(score, "Practice", Enum.Font.GothamBold, 13)
	practiceLabel.Position = UDim2.fromOffset(10, 49)
	practiceLabel.Size = UDim2.new(1, -20, 0, 15)
	practiceLabel.TextXAlignment = Enum.TextXAlignment.Right
	practiceLabel.TextColor3 = COLORS.Dim

	-- Elimination feed under the score panel.
	feedList = Instance.new("Frame")
	feedList.Name = "Feed"
	feedList.BackgroundTransparency = 1
	feedList.AnchorPoint = Vector2.new(1, 0)
	feedList.Position = UDim2.new(1, -24, 0, 90)
	feedList.Size = UDim2.fromOffset(320, 140)
	feedList.Parent = safe
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Right
	layout.Padding = UDim.new(0, 3)
	layout.Parent = feedList
end

local function updateLayout()
	local cam = Workspace.CurrentCamera
	if not cam then
		return
	end
	local vs = cam.ViewportSize
	local s = math.clamp(vs.Y / 1080, 0.7, 1.6)
	local width = math.min(vs.X, vs.Y * TUNING.SafeAspect)
	safeScale.Scale = s
	safe.Size = UDim2.fromOffset(width / s, vs.Y / s)
	centerScale.Scale = s
	local rs = rewardList:FindFirstChild("Scale")
	if rs and rs:IsA("UIScale") then
		rs.Scale = s
	end
end

------------------------------------------------------------------------------------------------------
-- Ammo and grapple

local function refreshAmmo()
	local w = WeaponController
	if not w or (w.MagazineSize or 0) <= 0 then
		ammoLabel.Text = "-- / --"
		ammoStatus.Text = "NO WEAPON"
		ammoBarFill.Size = UDim2.fromScale(0, 1)
		return
	end
	local ammo: number = w.Ammo or 0
	local mag: number = w.MagazineSize
	ammoLabel.Text = `{ammo} / {mag}`
	ammoBarFill.Size = UDim2.fromScale(math.clamp(ammo / mag, 0, 1), 1)
	if w.Reloading then
		local dots = string.rep(".", 1 + math.floor(os.clock() * 4) % 3)
		ammoStatus.Text = `RELOADING{dots}`
		ammoStatus.TextColor3 = COLORS.Warn
		ammoLabel.TextTransparency = 0.5
	elseif ammo <= 0 then
		ammoStatus.Text = "EMPTY  [R]"
		ammoStatus.TextColor3 = COLORS.Kill
		ammoLabel.TextTransparency = 0
	elseif ammo <= math.ceil(mag * 0.25) then
		ammoStatus.Text = "LOW  [R]"
		ammoStatus.TextColor3 = COLORS.Warn
		ammoLabel.TextTransparency = 0
	else
		ammoStatus.Text = "RIFLE"
		ammoStatus.TextColor3 = COLORS.Dim
		ammoLabel.TextTransparency = 0
	end
end

local function isAlive(): boolean
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	return humanoid ~= nil and humanoid.Health > 0
end

local function placeBracket(world: Vector3, color: Color3, size: number, key: string)
	local cam = Workspace.CurrentCamera
	if not cam then
		bracket.Visible = false
		return
	end
	local p, onScreen = cam:WorldToViewportPoint(world)
	if not onScreen or p.Z <= 0 then
		bracket.Visible = false
		return
	end
	bracket.Position = UDim2.fromOffset(p.X, p.Y)
	bracket.Size = UDim2.fromOffset(size, size)
	for _, part in bracketParts do
		part.BackgroundColor3 = color
	end
	bracketKey.Text = key
	bracketKey.TextColor3 = color
	bracket.Visible = true
end

local function refreshGrapple()
	local m = MovementController
	local g = m and m.Grapple
	if not g or not isAlive() then
		grappleStatus.Text = "--"
		grappleBox.BackgroundTransparency = 1
		grappleBarFill.Size = UDim2.fromScale(0, 1)
		bracket.Visible = false
		return
	end
	local now = os.clock()
	local phaseName: string = g.Phase or "Idle"
	local cooldownLeft = math.max(0, (g.CooldownEndsAt or 0) - now)

	if phaseName == "Attached" or phaseName == "Deploying" then
		grappleStatus.Text = if phaseName == "Attached" then "PULLING  -  let go to fly" else "DEPLOYING"
		grappleStatus.TextColor3 = COLORS.Pull
		grappleBox.BackgroundColor3 = COLORS.Pull
		grappleBox.BackgroundTransparency = 0
		grappleBox.Rotation = 45 -- diamond while active
		grappleBarFill.BackgroundColor3 = COLORS.Pull
		grappleBarFill.Size = UDim2.fromScale(1, 1)
		if typeof(g.Point) == "Vector3" then
			placeBracket(g.Point, COLORS.Pull, 22, "")
		else
			bracket.Visible = false
		end
		return
	end

	grappleBox.Rotation = 0
	if phaseName == "Retracting" or cooldownLeft > 0 then
		local total = math.max(0.05, Movement.Grapple.Cooldown)
		grappleStatus.Text = string.format("COOLDOWN  %.1fs", cooldownLeft)
		grappleStatus.TextColor3 = COLORS.Dim
		grappleBox.BackgroundTransparency = 1 -- hollow square = not ready
		grappleBarFill.BackgroundColor3 = COLORS.Dim
		grappleBarFill.Size = UDim2.fromScale(math.clamp(1 - cooldownLeft / total, 0, 1), 1)
		bracket.Visible = false
		return
	end

	-- Ready
	grappleBox.BackgroundColor3 = COLORS.Ready
	grappleBox.BackgroundTransparency = 0 -- filled square = ready
	grappleBarFill.BackgroundColor3 = COLORS.Ready
	grappleBarFill.Size = UDim2.fromScale(1, 1)
	local anchor: any, point: any = nil, nil
	if type(m.GetGrappleTarget) == "function" then
		anchor, point = m.GetGrappleTarget()
	end
	if anchor and typeof(point) == "Vector3" then
		grappleStatus.Text = "READY  -  TARGET LOCKED"
		grappleStatus.TextColor3 = COLORS.Ready
		placeBracket(point, COLORS.Ready, 34, "Q")
	else
		grappleStatus.Text = "READY  -  aim at a hook"
		grappleStatus.TextColor3 = COLORS.White
		bracket.Visible = false
	end
end

------------------------------------------------------------------------------------------------------
-- Hit marker

local function onHitConfirmed(payload: unknown)
	if type(payload) ~= "table" then
		return
	end
	local data = payload :: { [string]: any }
	if data.Target == "Destructible" then
		return -- props do not get the combat marker
	end
	local kill = data.Kill == true
	local head = data.Headshot == true
	hitToken += 1
	local token = hitToken

	local color = if kill then COLORS.Kill elseif head then COLORS.Head else COLORS.White
	local len = if kill then 14 else 8
	local thick = if kill then 3 else 2
	local dist = if kill then 13 else 10
	for _, tick in hitTicks do
		local dx = tick:GetAttribute("DirX") :: number
		local dy = tick:GetAttribute("DirY") :: number
		tick.BackgroundColor3 = color
		tick.Size = UDim2.fromOffset(thick, len)
		tick.Position = UDim2.new(0.5, dx * (dist + 4), 0.5, dy * (dist + 4))
		tick.BackgroundTransparency = 0
		tick.Visible = true
		TweenService:Create(tick, TweenInfo.new(0.08, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Position = UDim2.new(0.5, dx * dist, 0.5, dy * dist),
		}):Play()
	end
	hitDiamond.Visible = head
	local label = if kill and head then "HEADSHOT KILL" elseif kill then "KILL" elseif head then "HEAD" else ""
	hitText.Text = label
	hitText.TextColor3 = color
	hitText.Visible = label ~= ""

	task.delay(if kill then TUNING.KillTime else TUNING.HitTime, function()
		if token ~= hitToken then
			return
		end
		for _, tick in hitTicks do
			tick.Visible = false
		end
		hitDiamond.Visible = false
		hitText.Visible = false
	end)
end

------------------------------------------------------------------------------------------------------
-- Score and money

local function refreshMoney()
	cashLabel.Text = `${cash}`
	practiceLabel.Visible = seenPractice or phase == "Practice"
	practiceLabel.Text = `PRACTICE  ${practiceCash}`
end

local function refreshScore(extra: { [string]: any })
	if phase == "Practice" then
		scoreLabel.Text = "PRACTICE  |  no score"
		return
	end
	local scores = extra.Scores
	if type(scores) ~= "table" then
		scoreLabel.Text = "KILLS 0"
		return
	end
	local mine = tonumber(scores[tostring(player.UserId)]) or 0
	local leaderId: string? = nil
	local leaderKills = -1
	for id, kills in scores :: { [any]: any } do
		local k = tonumber(kills) or 0
		if k > leaderKills then
			leaderKills = k
			leaderId = tostring(id)
		end
	end
	if leaderId == nil or leaderKills <= 0 then
		scoreLabel.Text = `KILLS {mine}`
	elseif leaderId == tostring(player.UserId) or mine >= leaderKills then
		scoreLabel.Text = `KILLS {mine}  |  YOU LEAD`
	else
		local p = Players:GetPlayerByUserId(tonumber(leaderId) or 0)
		local name = if p then p.DisplayName else "?"
		scoreLabel.Text = `KILLS {mine}  |  LEAD {leaderKills} {name}`
	end
end

local function onMatchState(newPhase: string, extra: { [string]: any })
	phase = newPhase
	refreshScore(extra)
	refreshMoney()
end

------------------------------------------------------------------------------------------------------
-- Reward cards (queue + stack, never drop)

local pumpRewards: () -> ()

local function playSfx(name: string, speed: number?, volume: number?)
	local a = AudioController
	if a and type(a.Play) == "function" then
		a.Play(name, speed, volume)
	end
end

local function isHighlight(line: { [string]: any }): boolean
	local id = line.Id
	if type(id) ~= "string" then
		return false
	end
	for _, prefix in TUNING.RewardHighlightIds do
		if string.sub(id, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end

type RowSpec = { left: string, right: string, multiplier: boolean, highlight: boolean }

local function rowSpec(line: { [string]: any }): RowSpec
	local label = tostring(line.Label or line.Id or "")
	local highlight = isHighlight(line)
	if type(line.Multiplier) == "number" then
		local trimmed = string.gsub(label, "%s+[Mm]ultiplier$", "")
		return {
			left = trimmed,
			right = `x{fmtNumber(line.Multiplier)}`,
			multiplier = true,
			highlight = highlight,
		}
	end
	if type(line.Amount) == "number" then
		return {
			left = label,
			right = `+${fmtNumber(line.Amount)}`,
			multiplier = false,
			highlight = highlight,
		}
	end
	return { left = label, right = "", multiplier = false, highlight = highlight }
end

-- One revealable row: a layout holder that keeps its size, and an inner frame that slides and pops in.
type Row = { holder: Frame, inner: Frame, scale: UIScale, labels: { TextLabel }, fill: number, big: boolean }

local function makeRow(parent: Instance, order: number, height: number, highlight: boolean): Row
	local holder = Instance.new("Frame")
	holder.Name = `Row{order}`
	holder.LayoutOrder = order
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.new(1, 0, 0, height)
	holder.Parent = parent
	local inner = Instance.new("Frame")
	inner.Name = "Inner"
	inner.AnchorPoint = Vector2.new(0, 0.5)
	inner.Position = UDim2.new(0, -TUNING.RewardSlide, 0.5, 0)
	inner.Size = UDim2.fromScale(1, 1)
	inner.BorderSizePixel = 0
	inner.BackgroundColor3 = COLORS.Money
	inner.BackgroundTransparency = 1
	inner.Parent = holder
	if highlight then
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 4)
		c.Parent = inner
	end
	local scale = Instance.new("UIScale")
	scale.Parent = inner
	return {
		holder = holder,
		inner = inner,
		scale = scale,
		labels = {},
		fill = if highlight then 0.05 else 1,
		big = highlight,
	}
end

local function rowLabel(row: Row, name: string, font: Enum.Font, size: number, color: Color3): TextLabel
	local l = text(row.inner, name, font, size)
	l.TextColor3 = color
	l.TextTransparency = 1
	local s = l:FindFirstChildOfClass("UIStroke")
	if s then
		s.Transparency = 1
	end
	table.insert(row.labels, l)
	return l
end

local function revealRow(row: Row, fast: boolean)
	local t = if fast then TUNING.RewardLinePop * 0.6 else TUNING.RewardLinePop
	local info = TweenInfo.new(t, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(row.inner, info, {
		Position = UDim2.new(0, 0, 0.5, 0),
		BackgroundTransparency = row.fill,
	}):Play()
	for _, l in row.labels do
		TweenService:Create(l, info, { TextTransparency = 0 }):Play()
		local s = l:FindFirstChildOfClass("UIStroke")
		if s and l:GetAttribute("NoStroke") ~= true then
			TweenService:Create(s, info, { Transparency = 0.25 }):Play()
		end
	end
	row.scale.Scale = if row.big then TUNING.RewardHighlightPop else 1.15
	TweenService:Create(row.scale, TweenInfo.new(t * 1.6, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Scale = 1,
	}):Play()
end

local function showReward(summary: { [string]: any })
	rewardActive += 1
	rewardOrder -= 1 -- newest on top
	local practice = summary.Practice == true
	local lines: { any } = if type(summary.Lines) == "table" then summary.Lines else {}
	local total = tonumber(summary.Total) or 0
	local title = if type(summary.Title) == "string" and summary.Title ~= "" then summary.Title else nil

	local card = panel(rewardList, "Reward")
	card.LayoutOrder = rewardOrder
	card.Size = UDim2.fromOffset(TUNING.RewardCardWidth, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	local cardScale = Instance.new("UIScale")
	cardScale.Parent = card
	-- Left edge bar: a shape cue for "money for you" (solid = real cash, thin = practice).
	local edge = Instance.new("Frame")
	edge.Name = "Edge"
	edge.Size = UDim2.new(0, if practice then 2 else 4, 1, 0)
	edge.BorderSizePixel = 0
	edge.BackgroundColor3 = if practice then COLORS.Dim else COLORS.Money
	edge.Parent = card
	local content = Instance.new("Frame")
	content.Name = "Content"
	content.BackgroundTransparency = 1
	content.Size = UDim2.new(1, 0, 0, 0)
	content.AutomaticSize = Enum.AutomaticSize.Y
	content.Parent = card
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = content
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 2)
	layout.Parent = content

	if practice then
		local head = text(content, "PracticeTag", Enum.Font.GothamBlack, 12)
		head.LayoutOrder = 0
		head.Size = UDim2.new(1, 0, 0, 14)
		head.TextXAlignment = Enum.TextXAlignment.Left
		head.TextColor3 = COLORS.Dim
		head.Text = "PRACTICE MONEY (not competitive)"
	end

	-- Every line is built up front (card keeps its size) and revealed in order.
	local rows: { Row } = {}
	local subtotal = 0
	local mult = 1
	for i, raw in lines do
		if type(raw) ~= "table" then
			continue
		end
		local line = raw :: { [string]: any }
		if type(line.Amount) == "number" then
			subtotal += line.Amount
		end
		if type(line.Multiplier) == "number" then
			mult *= line.Multiplier
		end
		local spec = rowSpec(line)
		local hl = spec.highlight and not practice
		local row = makeRow(content, i, if hl then 24 else 19, hl)
		local ink = if hl then COLORS.Panel elseif spec.multiplier then COLORS.Head else COLORS.White
		local leftX = 0
		if hl then
			-- Shape cue for the trickshot line: a ">>" chevron tag on a filled bar (not color alone).
			local chev = rowLabel(row, "Chevron", Enum.Font.GothamBlack, 16, ink)
			chev:SetAttribute("NoStroke", true)
			chev.Position = UDim2.fromOffset(4, 0)
			chev.Size = UDim2.new(0, 22, 1, 0)
			chev.Text = ">>"
			leftX = 28
		end
		local left = rowLabel(
			row,
			"Label",
			if hl then Enum.Font.GothamBlack else Enum.Font.GothamBold,
			if hl then 16 else 15,
			ink
		)
		left.Position = UDim2.fromOffset(leftX, 0)
		left.Size = UDim2.new(1, -(leftX + 70), 1, 0)
		left.TextXAlignment = Enum.TextXAlignment.Left
		-- Long labels shrink to fit instead of being cut off (narrow cards, long config labels).
		left.TextScaled = true
		local fit = Instance.new("UITextSizeConstraint")
		fit.MaxTextSize = if hl then 16 else 15
		fit.MinTextSize = 9
		fit.Parent = left
		left.Text = if hl then string.upper(spec.left) else spec.left
		local right = rowLabel(row, "Value", Enum.Font.GothamBlack, if spec.multiplier then 20 else 16, ink)
		right.AnchorPoint = Vector2.new(1, 0)
		right.Position = UDim2.new(1, -4, 0, 0)
		right.Size = UDim2.new(0, 70, 1, 0)
		right.TextXAlignment = Enum.TextXAlignment.Right
		right.Text = spec.right
		if hl then
			left:SetAttribute("NoStroke", true)
			right:SetAttribute("NoStroke", true)
		end
		table.insert(rows, row)
	end

	-- Total: counts up from 0. The math beside it is display only; the number is the server's Total.
	local totalRow = makeRow(content, #lines + 1, 34, false)
	local totalColor = if practice then COLORS.Dim else COLORS.Money
	local totalLabel = rowLabel(totalRow, "Amount", Enum.Font.GothamBlack, 28, totalColor)
	totalLabel.Size = UDim2.new(0.55, 0, 1, 0)
	totalLabel.TextXAlignment = Enum.TextXAlignment.Left
	totalLabel.Text = "+$0"
	if mult ~= 1 and subtotal > 0 then
		local mathLabel = rowLabel(totalRow, "Math", Enum.Font.GothamBold, 14, COLORS.Dim)
		mathLabel.AnchorPoint = Vector2.new(1, 0)
		mathLabel.Position = UDim2.new(1, -4, 0, 0)
		mathLabel.Size = UDim2.new(0.45, 0, 1, 0)
		mathLabel.TextXAlignment = Enum.TextXAlignment.Right
		mathLabel.Text = `${fmtNumber(subtotal)} x{fmtNumber(mult)}`
	end

	-- Title stamp (e.g. SPECIAL DELIVERY, text from the server summary / config): the punchline.
	local stamp: Frame? = nil
	local stampScale: UIScale? = nil
	if title then
		local holder = Instance.new("Frame")
		holder.Name = "TitleRow"
		holder.LayoutOrder = #lines + 2
		holder.BackgroundTransparency = 1
		holder.Size = UDim2.new(1, 0, 0, 34)
		holder.Parent = content
		local tag = Instance.new("Frame")
		tag.Name = "Stamp"
		tag.AnchorPoint = Vector2.new(0.5, 0.5)
		tag.Position = UDim2.fromScale(0.5, 0.5)
		tag.Size = UDim2.new(1, -8, 0, 30)
		tag.Rotation = -3
		tag.BorderSizePixel = 0
		tag.BackgroundColor3 = if practice then COLORS.Dim else COLORS.Head
		tag.Visible = false
		tag.Parent = holder
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 4)
		corner.Parent = tag
		local border = Instance.new("UIStroke")
		border.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		border.Color = COLORS.Outline
		border.Thickness = 2
		border.Parent = tag
		local tl = Instance.new("TextLabel")
		tl.Name = "Title"
		tl.BackgroundTransparency = 1
		tl.Size = UDim2.fromScale(1, 1)
		tl.Font = Enum.Font.GothamBlack
		tl.TextScaled = true
		tl.TextColor3 = COLORS.Panel
		tl.Text = `!! {string.upper(title)} !!`
		tl.Parent = tag
		local tlPad = Instance.new("UIPadding")
		tlPad.PaddingTop = UDim.new(0, 3)
		tlPad.PaddingBottom = UDim.new(0, 3)
		tlPad.Parent = tl
		local sc = Instance.new("UIScale")
		sc.Parent = tag
		stamp = tag
		stampScale = sc
	end

	task.spawn(function()
		local fast = #rewardQueue > 0 -- others waiting: reveal quicker, never skip
		local delay = if fast then TUNING.RewardLineDelay * 0.6 else TUNING.RewardLineDelay
		for i, row in rows do
			if not card.Parent then
				break
			end
			revealRow(row, fast)
			if row.big then
				playSfx("RewardBig")
				task.wait(delay * 2) -- let the trickshot line land on its own beat
			else
				playSfx("RewardTick", 1 + 0.08 * (i - 1))
				task.wait(delay)
			end
		end
		-- Count up the total (time based, so it ends on the exact number at any frame rate).
		revealRow(totalRow, fast)
		local countTime = if fast then TUNING.RewardCountTime * 0.6 else TUNING.RewardCountTime
		local t0 = os.clock()
		while card.Parent do
			local a = math.clamp((os.clock() - t0) / math.max(countTime, 1e-3), 0, 1)
			local eased = 1 - (1 - a) * (1 - a)
			totalLabel.Text = `+${math.floor(total * eased + 0.5)}`
			if a >= 1 then
				break
			end
			task.wait()
		end
		totalLabel.Text = `+${fmtNumber(total)}`
		playSfx("RewardTotal")
		local tag = stamp
		local sc = stampScale
		if tag and sc then
			tag.Visible = true
			sc.Scale = TUNING.RewardStampFrom
			TweenService:Create(
				sc,
				TweenInfo.new(TUNING.RewardStampTime, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
				{ Scale = 1 }
			):Play()
			playSfx("RewardBig", 1.25)
		end
		-- Stay; leave sooner while others wait so the queue drains without dropping anything.
		local stay = 0
		while true do
			local limit = if #rewardQueue > 0 then TUNING.RewardCardTimeBusy else TUNING.RewardCardTime
			if stay >= limit then
				break
			end
			stay += task.wait(0.1)
		end
		if card.Parent then
			local out = TweenService:Create(
				cardScale,
				TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Scale = 0 }
			)
			out:Play()
			task.wait(0.12)
		end
		card:Destroy()
		rewardActive -= 1
		pumpRewards()
	end)
end

pumpRewards = function()
	while rewardActive < TUNING.RewardMaxVisible and #rewardQueue > 0 do
		local summary = table.remove(rewardQueue, 1) :: { [string]: any }
		showReward(summary)
	end
end

local function onRewardPopup(payload: unknown)
	if type(payload) ~= "table" then
		return
	end
	local summary = payload :: { [string]: any }
	-- Balance is the server's number for the pot this award went into; show it right away.
	local balance = tonumber(summary.Balance)
	if summary.Practice == true then
		seenPractice = true
		if balance then
			practiceCash = balance
		end
	elseif balance then
		cash = balance
	end
	refreshMoney()
	table.insert(rewardQueue, summary)
	pumpRewards()
end

------------------------------------------------------------------------------------------------------
-- Elimination feed

local function isMe(name: unknown): boolean
	return type(name) == "string" and (name == player.Name or name == player.DisplayName)
end

local function onEliminationFeed(payload: unknown)
	if type(payload) ~= "table" then
		return
	end
	local data = payload :: { [string]: any }
	local killer = if type(data.Killer) == "string" then data.Killer else "?"
	local victim = if type(data.Victim) == "string" then data.Victim else "?"
	feedOrder += 1

	local row = panel(feedList, "Entry")
	row.LayoutOrder = -feedOrder -- newest on top
	row.AutomaticSize = Enum.AutomaticSize.X
	row.Size = UDim2.fromOffset(0, 22)
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 6)
	pad.PaddingRight = UDim.new(0, 6)
	pad.Parent = row
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 6)
	layout.Parent = row

	local order = 0
	local function piece(str: string, color: Color3, font: Enum.Font)
		order += 1
		local l = text(row, `P{order}`, font, 14)
		l.LayoutOrder = order
		l.AutomaticSize = Enum.AutomaticSize.X
		l.Size = UDim2.fromOffset(0, 18)
		l.Text = str
		l.TextColor3 = color
	end
	-- Names: you = light blue with a [YOU] tag, everyone else is an opponent in FFA (orange).
	local function name(n: string)
		if isMe(n) then
			piece("[YOU]", COLORS.Friendly, Enum.Font.GothamBlack)
		else
			piece(n, COLORS.Opponent, Enum.Font.GothamBold)
		end
	end
	name(killer)
	piece(if data.Headshot == true then ">> HS >>" else ">>", COLORS.White, Enum.Font.GothamBlack)
	name(victim)
	if type(data.Title) == "string" and data.Title ~= "" then
		piece(`"{data.Title}"`, COLORS.Head, Enum.Font.GothamBlack)
	end
	if isMe(killer) or isMe(victim) then
		-- Outline around rows that involve you (shape cue in addition to the [YOU] text).
		local st = Instance.new("UIStroke")
		st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		st.Color = COLORS.Friendly
		st.Thickness = 1
		st.Parent = row
	end

	-- Trim to the newest FeedMax rows.
	local entries = {}
	for _, child in feedList:GetChildren() do
		if child:IsA("Frame") then
			table.insert(entries, child)
		end
	end
	table.sort(entries, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for i = TUNING.FeedMax + 1, #entries do
		entries[i]:Destroy()
	end
	task.delay(TUNING.FeedTime, function()
		if row.Parent then
			row:Destroy()
		end
	end)
end

------------------------------------------------------------------------------------------------------
-- Lifecycle

local function onRenderStep()
	refreshGrapple()
	local w = WeaponController
	if w and w.Reloading then
		refreshAmmo() -- animate the dots
	end
end

function HudController.Init(registry: { [string]: any })
	MovementController = registry.MovementController
	WeaponController = registry.WeaponController
	MatchHudController = registry.MatchHudController
	AudioController = registry.AudioController
end

function HudController.Start()
	gui = Instance.new("ScreenGui")
	gui.Name = "KartonHud"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	pcall(function() -- full viewport, same space as the camera (older clients may lack ScreenInsets)
		(gui :: any).ScreenInsets = Enum.ScreenInsets.None
	end)
	gui.DisplayOrder = 4
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	buildBracket(gui)
	buildSafe(gui)
	buildCenter(gui)
	updateLayout()
	refreshAmmo()
	refreshMoney()
	scoreLabel.Text = "KILLS 0"

	local cam = Workspace.CurrentCamera
	if cam then
		cam:GetPropertyChangedSignal("ViewportSize"):Connect(updateLayout)
	end
	gui.Parent = player:WaitForChild("PlayerGui")

	if WeaponController and WeaponController.AmmoChanged then
		WeaponController.AmmoChanged:Connect(refreshAmmo)
	end
	if WeaponController and WeaponController.HitConfirmed then
		WeaponController.HitConfirmed:Connect(onHitConfirmed)
	else
		Net.Event("HitConfirmed").OnClientEvent:Connect(onHitConfirmed)
	end
	Net.Event("RewardPopup").OnClientEvent:Connect(onRewardPopup)
	Net.Event("EliminationFeed").OnClientEvent:Connect(onEliminationFeed)

	if MatchHudController and MatchHudController.StateChanged then
		MatchHudController.StateChanged:Connect(onMatchState)
		local p, extra = MatchHudController.GetState()
		if p then
			onMatchState(p, extra)
		end
	else
		warn("[Karton] HudController: MatchHudController missing; no score display")
	end

	RunService:BindToRenderStep(HUD_STEP, Enum.RenderPriority.Camera.Value + 3, onRenderStep)

	while true do
		refreshAmmo() -- cheap safety net if a signal is missed (respawn, server correction)
		task.wait(0.25)
	end
end

return HudController
