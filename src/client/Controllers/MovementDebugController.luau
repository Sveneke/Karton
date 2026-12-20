--!strict
--[[
	MovementDebugController (owner: karton-movement). STUDIO ONLY: does nothing unless RunService:IsStudio().

	F3 (DebugOverlay)   toggle a small top-left overlay: FPS and frame time, simulated cap, move state,
	                    horizontal / vertical speed, grapple phase, time since release, cooldown left,
	                    release float left, gravity, last grapple end reason, and the run log.
	F4 (DebugFrameCap)  cycle a simulated frame cap: off / 30 / 15 / 10 FPS (busy-waits in a render step,
	                    so physics substeps the way it does on a slow machine).
	F6 (DebugRunReset)  clear the run log.

	Overlay line "grounded" (Build 02 overhaul): MovementController's own ground check (filtered, with the raw
	contact and the feet gap above the floor) and the horizontal mover's target speed ("off" while the
	grapple pulls). "BUMP" marks a frame where a collision made the model adopt the real velocity.

	Run log (last 6 runs, newest first) so successive runs on the same route can be compared:
	  - A run starts the first time the character leaves the ground while no run is active (after spawning,
	    after landing on a spawn pad, or after the previous run ended).
	  - It ends on a RewardPopup (the payout), death, respawn, fall recovery, landing back on a spawn pad, or
	    10 s grounded (the idle tail is not counted). Spawn-pad hops shorter than MIN_RUN_SECONDS are dropped.
	  - Each run records duration, top horizontal speed, airtime, max fall speed (includes the landing
	    impact estimate from MovementController.Landed), average FPS and how it ended.

	Reads MovementController.GetDebugInfo / Landed / State. Uses only existing remotes (RewardPopup, listen
	only). Input comes from InputController actions; bound once in Start; per-character connections are
	replaced on every CharacterAdded. Debug values below are TEMP.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local TagsModule = require(Shared.Tags)

local Tags = TagsModule.Tags
local Attributes = TagsModule.Attributes

local MAX_RUNS = 6 -- TEMP
local IDLE_END_SECONDS = 10 -- TEMP grounded this long ends a run
local MIN_RUN_SECONDS = 1.5 -- TEMP shorter runs that end on a spawn pad are dropped (hops)
local TEXT_REFRESH = 0.1 -- TEMP overlay text refresh interval (s)
local FPS_WINDOW = 0.5 -- TEMP FPS averaging window (s)
local FRAME_CAPS = { 0, 30, 15, 10 } -- 0 = off
local CAP_STEP_NAME = "KartonDebugFrameCap"

local GROUNDED_STATES: { [string]: boolean } = { Ground = true, Sprint = true, Slide = true }

type Run = {
	startedAt: number,
	duration: number,
	topSpeed: number,
	airtime: number,
	maxFall: number,
	frames: number,
	frameTime: number,
	cause: string,
}

local MovementDebugController = {
	Priority = 90,
}

local player = Players.LocalPlayer
local MovementController: any = nil
local InputController: any = nil

local enabled = false
local overlayVisible = false
local capIndex = 1
local lastCapStamp = 0

local gui: ScreenGui? = nil
local label: TextLabel? = nil
local textDirty = true
local lastTextAt = -math.huge

-- FPS
local fpsFrames = 0
local fpsTime = 0
local fps = 0
local frameMs = 0

-- Runs
local active: Run? = nil
local runs: { Run } = {}
local groundedSince: number? = nil
local alive = false
local charConns: { RBXScriptConnection } = {}

local footParams = RaycastParams.new()
footParams.FilterType = Enum.RaycastFilterType.Exclude

------------------------------------------------------------------------------------------------------
-- Run log

local function endRun(cause: string, endedAt: number?)
	local run = active
	if not run then
		return
	end
	active = nil
	groundedSince = nil
	local finish = endedAt or os.clock()
	run.duration = math.max(finish - run.startedAt, 0)
	run.cause = cause
	table.insert(runs, 1, run)
	while #runs > MAX_RUNS do
		table.remove(runs)
	end
	textDirty = true
end

local function dropRun()
	active = nil
	groundedSince = nil
	textDirty = true
end

local function startRun(now: number)
	active = {
		startedAt = now,
		duration = 0,
		topSpeed = 0,
		airtime = 0,
		maxFall = 0,
		frames = 0,
		frameTime = 0,
		cause = "",
	}
	groundedSince = nil
	textDirty = true
end

local function standingOnSpawn(): boolean
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not character or not root or not root:IsA("BasePart") then
		return false
	end
	footParams.FilterDescendantsInstances = { character }
	local hit = Workspace:Raycast(root.Position, Vector3.new(0, -8, 0), footParams)
	return hit ~= nil and CollectionService:HasTag(hit.Instance, Tags.Spawn)
end

local function onLanded(impact: number)
	local run = active
	if not run then
		return
	end
	run.maxFall = math.max(run.maxFall, impact)
	if standingOnSpawn() then
		local now = os.clock()
		if now - run.startedAt < MIN_RUN_SECONDS then
			dropRun()
		else
			endRun("Back at spawn", now)
		end
	end
end

local function onRewardPopup(summary: any)
	if not active then
		return
	end
	local total = if type(summary) == "table" and type(summary.Total) == "number" then summary.Total else nil
	local practice = type(summary) == "table" and summary.Practice == true
	endRun(if total then `Reward +${total}{if practice then " (practice)" else ""}` else "Reward")
end

------------------------------------------------------------------------------------------------------
-- Overlay

local function fmt(n: number?, decimals: number): string
	if n == nil then
		return "-"
	end
	return string.format(`%.{decimals}f`, n)
end

local function capText(): string
	local cap = FRAME_CAPS[capIndex]
	return if cap == 0 then "off" else `{cap} FPS`
end

local function buildText(): string
	local lines = {
		"MOVEMENT DEBUG  F3 hide  F4 cap  F6 clear log",
		`FPS {fmt(fps, 1)}  frame {fmt(frameMs, 1)} ms  cap {capText()}`,
	}
	local info = if MovementController then MovementController.GetDebugInfo() else nil
	if info then
		table.insert(lines, `state {info.State}  grapple {info.GrapplePhase}`)
		table.insert(lines, `speed H {fmt(info.Speed, 1)}  V {fmt(info.VerticalSpeed, 1)} studs/s`)
		-- Build 02 overhaul: own ground check and the horizontal mover (guarded: older controllers lack them)
		if info.Grounded ~= nil then
			local gap = fmt(info.GroundGap, 2)
			local mover = if info.MoverActive then fmt(info.TargetSpeed, 1) else "off"
			local bump = if info.Bumped then "  BUMP" else ""
			table.insert(
				lines,
				`grounded {if info.Grounded then "yes" else "no"} (raw {if info.RawGrounded
					then "yes"
					else "no"}` .. `, gap {gap})  target {mover}{bump}`
			)
		end
		local since, cooldown, float =
			fmt(info.SinceRelease, 2), fmt(info.CooldownLeft, 2), fmt(info.FloatLeft, 2)
		table.insert(lines, `release {since}s ago  cooldown {cooldown}  float {float}`)
		table.insert(lines, `gravity {fmt(info.Gravity, 1)}  last end {info.LastEndReason or "-"}`)
		local yn = function(b: boolean): string
			return if b then "yes" else "no"
		end
		table.insert(
			lines,
			`input shift {yn(info.ShiftDown)}  sprint {yn(info.SprintHeld)}  move {fmt(info.MoveInput, 2)}`
				.. `  controls {yn(info.HasControls)}  char {yn(info.HasCharacter)}  walkspeed {fmt(
					info.WalkSpeed,
					1
				)}`
		)
		if info.StepError then
			table.insert(lines, `STEP ERROR {string.sub(info.StepError, 1, 120)}`)
		end
	else
		table.insert(lines, "MovementController missing")
	end
	local run = active
	if run then
		local elapsed, top = fmt(os.clock() - run.startedAt, 2), fmt(run.topSpeed, 1)
		local air, fall = fmt(run.airtime, 2), fmt(run.maxFall, 1)
		table.insert(lines, `run  {elapsed}s  top {top}  air {air}s  fall {fall}`)
	else
		table.insert(lines, "run  waiting (leave the ground to start)")
	end
	table.insert(lines, "#   time    top    air    fall  fps  end")
	for i, r in runs do
		local avgFps = if r.frameTime > 0 then r.frames / r.frameTime else 0
		table.insert(
			lines,
			string.format(
				"%d %6.2fs %5.1f %5.2fs %5.1f %4.0f  %s",
				i,
				r.duration,
				r.topSpeed,
				r.airtime,
				r.maxFall,
				avgFps,
				r.cause
			)
		)
	end
	return table.concat(lines, "\n")
end

local function buildGui()
	local playerGui = player:WaitForChild("PlayerGui")
	local screen = Instance.new("ScreenGui")
	screen.Name = "KartonMovementDebug"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = 50
	screen.Enabled = overlayVisible

	local text = Instance.new("TextLabel")
	text.Name = "Info"
	text.AnchorPoint = Vector2.new(0, 0)
	text.Position = UDim2.fromOffset(8, 64) -- below the Roblox top bar, far from the reticle
	text.Size = UDim2.fromOffset(440, 0)
	text.AutomaticSize = Enum.AutomaticSize.Y
	text.BackgroundColor3 = Color3.new(0, 0, 0)
	text.BackgroundTransparency = 0.45
	text.BorderSizePixel = 0
	text.Font = Enum.Font.Code
	text.TextSize = 13
	text.TextColor3 = Color3.fromRGB(235, 245, 255)
	text.TextXAlignment = Enum.TextXAlignment.Left
	text.TextYAlignment = Enum.TextYAlignment.Top
	text.RichText = false
	text.Text = ""
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 6)
	pad.PaddingRight = UDim.new(0, 6)
	pad.PaddingTop = UDim.new(0, 4)
	pad.PaddingBottom = UDim.new(0, 4)
	pad.Parent = text
	text.Parent = screen

	screen.Parent = playerGui
	gui = screen
	label = text
end

local function setOverlay(visible: boolean)
	overlayVisible = visible
	local screen = gui
	if screen then
		screen.Enabled = visible
	end
	textDirty = true
end

------------------------------------------------------------------------------------------------------
-- Frame cap (simulated low FPS)

local function capStep()
	local cap = FRAME_CAPS[capIndex]
	if cap == 0 then
		lastCapStamp = os.clock()
		return
	end
	local untilTime = lastCapStamp + 1 / cap
	while os.clock() < untilTime do
		-- busy-wait: blocks the frame like a slow machine would
	end
	lastCapStamp = os.clock()
end

------------------------------------------------------------------------------------------------------
-- Per frame

local function onHeartbeat(dt: number)
	-- FPS over a short window
	fpsFrames += 1
	fpsTime += dt
	if fpsTime >= FPS_WINDOW then
		fps = fpsFrames / fpsTime
		frameMs = fpsTime / fpsFrames * 1000
		fpsFrames = 0
		fpsTime = 0
		textDirty = true
	end

	local now = os.clock()
	if MovementController and alive then
		local state: string = MovementController.State
		local grounded = GROUNDED_STATES[state] == true
		local run = active
		if not run and not grounded then
			startRun(now)
			run = active
		end
		if run then
			local info = MovementController.GetDebugInfo()
			run.topSpeed = math.max(run.topSpeed, info.Speed)
			run.maxFall = math.max(run.maxFall, -info.VerticalSpeed)
			run.frames += 1
			run.frameTime += dt
			if grounded then
				local since = groundedSince or now
				groundedSince = since
				if now - since >= IDLE_END_SECONDS then
					endRun("Idle 10s", since)
				end
			else
				run.airtime += dt
				groundedSince = nil
			end
		end
	end

	if overlayVisible and (textDirty or now - lastTextAt >= TEXT_REFRESH) then
		textDirty = false
		lastTextAt = now
		local l = label
		if l then
			l.Text = buildText()
		end
	end
end

------------------------------------------------------------------------------------------------------
-- Character lifecycle

local function clearCharConns()
	for _, conn in charConns do
		conn:Disconnect()
	end
	table.clear(charConns)
end

local function onCharacterAdded(character: Model)
	clearCharConns()
	endRun("Respawn")
	alive = false
	local humanoid = character:WaitForChild("Humanoid", 10)
	if player.Character ~= character or not humanoid or not humanoid:IsA("Humanoid") then
		return
	end
	alive = (humanoid :: Humanoid).Health > 0
	table.insert(
		charConns,
		(humanoid :: Humanoid).Died:Connect(function()
			alive = false
			endRun("Died")
		end)
	)
	table.insert(
		charConns,
		character:GetAttributeChangedSignal(Attributes.RecoveredAt):Connect(function()
			endRun("Fall recovery")
		end)
	)
end

------------------------------------------------------------------------------------------------------
-- Lifecycle

function MovementDebugController.Init(registry: { [string]: any })
	enabled = RunService:IsStudio()
	if not enabled then
		return
	end
	MovementController = registry.MovementController
	InputController = registry.InputController
end

function MovementDebugController.Start()
	if not enabled then
		return -- never active outside Studio
	end
	buildGui()

	if InputController then
		InputController.ActionBegan:Connect(function(action: string)
			if action == "DebugOverlay" then
				setOverlay(not overlayVisible)
			elseif action == "DebugFrameCap" then
				capIndex = capIndex % #FRAME_CAPS + 1
				lastCapStamp = os.clock()
				textDirty = true
				print(`[Karton] Movement debug: simulated frame cap {capText()}`)
			elseif action == "DebugRunReset" then
				table.clear(runs)
				dropRun()
			end
		end)
	else
		warn("[Karton] MovementDebugController: InputController missing; debug keys disabled")
	end

	if MovementController and MovementController.Landed then
		MovementController.Landed:Connect(onLanded)
	end
	Net.Event("RewardPopup").OnClientEvent:Connect(onRewardPopup)

	RunService:BindToRenderStep(CAP_STEP_NAME, Enum.RenderPriority.Last.Value, capStep)
	RunService.Heartbeat:Connect(onHeartbeat)

	player.CharacterAdded:Connect(onCharacterAdded)
	if player.Character then
		task.spawn(onCharacterAdded, player.Character)
	end
end

return MovementDebugController
