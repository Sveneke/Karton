--!strict
--[[
	MatchService (karton-match): match phases, round reset and the single spawning owner.

	Phases (timings TEMP in Shared.Config.Match):
	  Practice    fewer than MinPlayersForRound players. Solo play is instant: spawn armed, practice
	              target present (PracticeTargetService), practice money only, no scores.
	  Starting    round reset, everyone respawned at protected pads, combat off.
	  InProgress  current mode (Build 01: FreeForAll) until ScoreToWin, TimeLimit or a player leaves.
	              The server polls the end condition itself, so a missing client never freezes a round.
	  Ending      winner shown, combat off, then straight into the next round (or Practice).

	Round reset order: combat off -> WeaponService + Economy ledgers -> DestructionService.ResetAll ->
	RoundScores.Reset -> ClearCredit all -> respawn all -> RoundReset:Fire(round) -> combat on
	(when the next phase is InProgress / Practice).

	Spawning: Players.CharacterAutoLoads = false. Every LoadCharacter goes through spawnNow, which is
	guarded per player (one load in flight, one pending respawn timer, cancelled on leave).

	MatchState(phase, { Duration (remaining s), EndsAt (server time), Mode, Round, Scores =
	{ [userIdString] = kills }, Winner?, WinnerUserId?, Reason? }) is broadcast on every phase change and
	score change, and sent to each player on join.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Signal = require(Shared.Util.Signal)
local Types = require(Shared.Types)
local MatchConfig = require(Shared.Config.Match)
local CharacterLook = require(Shared.Config.CharacterLook)
local RoundScores = require(Shared.Rules.RoundScores)
local RoundRules = require(Shared.Rules.RoundRules)
local LifeIds = require(script.Parent.Parent.Lib.LifeIds)

local MatchService = {
	Priority = 50,
	Phase = "Practice" :: Types.MatchPhase,
	Round = 0,
	PhaseChanged = Signal.new() :: Signal.Signal<Types.MatchPhase>,
	RoundReset = Signal.new() :: Signal.Signal<number>,
}

local GameModeService
local WeaponService
local EconomyService
local MovementService
local DestructionService
local ArenaService

local stateEvent: RemoteEvent

local scores = RoundScores.new()
local present: { [Player]: boolean } = {}
local loading: { [Player]: boolean } = {} -- a LoadCharacter is in flight
local respawnToken: { [Player]: number } = {} -- bump to cancel a pending respawn timer
local liveCharacter: { [Player]: Model } = {} -- the character this service set up and still tracks
local reservedPads: { [BasePart]: number } = {} -- pad -> os.clock() when last used
local lookCache: { [Player]: HumanoidDescription } = {} -- Build 02 lanky body, built once per player
local started = false

local phaseEndsAt = 0 -- server time; 0 = no countdown
local endInfo: { [string]: any }? = nil -- Winner fields while Ending

--------------------------------------------------------------------------------------------------
-- State broadcast

local function playerCount(): number
	local n = 0
	for _ in present do
		n += 1
	end
	return n
end

local function buildExtra(): { [string]: any }
	local now = Workspace:GetServerTimeNow()
	local remaining = if phaseEndsAt > 0 then math.max(0, phaseEndsAt - now) else 0
	local scoreTable: { [string]: number } = {}
	for userId, kills in scores.kills do
		scoreTable[tostring(userId)] = kills
	end
	local mode = GameModeService.Current
	local extra: { [string]: any } = {
		Duration = remaining,
		EndsAt = if phaseEndsAt > 0 then phaseEndsAt else nil,
		Mode = if mode then mode.Id else MatchConfig.PracticeModeId,
		Round = MatchService.Round,
		Scores = scoreTable,
	}
	if endInfo then
		for k, v in endInfo do
			extra[k] = v
		end
	end
	return extra
end

local function broadcast()
	stateEvent:FireAllClients(MatchService.Phase, buildExtra())
end

local function setPhase(phase: Types.MatchPhase, duration: number)
	phaseEndsAt = if duration > 0 then Workspace:GetServerTimeNow() + duration else 0
	if phase ~= "Ending" then
		endInfo = nil
	end
	local changed = MatchService.Phase ~= phase
	MatchService.Phase = phase
	broadcast()
	if changed then
		MatchService.PhaseChanged:Fire(phase)
	end
	print(`[Karton] Match phase: {phase} (round {MatchService.Round})`)
end

--------------------------------------------------------------------------------------------------
-- Spawning (sole owner)

local function livingRoots(except: Player): { Vector3 }
	local result = {}
	for player in present do
		if player == except then
			continue
		end
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
			table.insert(result, root.Position)
		end
	end
	return result
end

local function pickPad(player: Player): BasePart?
	local mode = GameModeService.Current
	local isPractice = mode == nil or mode.Id == MatchConfig.PracticeModeId
	local pads = if isPractice
		then ArenaService.GetSpawns(MatchConfig.PracticeSpawnGroup)
		else ArenaService.GetSpawns()
	if #pads == 0 then
		pads = ArenaService.GetSpawns()
	end
	if #pads == 0 then
		return nil
	end

	-- Threats: living enemies plus pads someone just spawned on (simultaneous round-start spawns).
	local threats = if isPractice then {} else livingRoots(player)
	local now = os.clock()
	for pad, usedAt in reservedPads do
		if now - usedAt < MatchConfig.SpawnReserveSeconds and pad.Parent then
			table.insert(threats, pad.Position)
		else
			reservedPads[pad] = nil
		end
	end

	-- Shuffle first so ties do not always pick the same pad.
	local order = table.clone(pads)
	for i = #order, 2, -1 do
		local j = math.random(1, i)
		order[i], order[j] = order[j], order[i]
	end
	local minDistances: { number } = {}
	for i, pad in order do
		local nearest = math.huge
		for _, pos in threats do
			nearest = math.min(nearest, (pad.Position - pos).Magnitude)
		end
		minDistances[i] = nearest
	end
	local index = RoundRules.FarthestIndex(minDistances)
	return if index then order[index] else nil
end

local function padCFrame(pad: BasePart, character: Model): CFrame
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local rootHeight = if humanoid and root then humanoid.HipHeight + root.Size.Y / 2 else 3
	local top = pad.Position + Vector3.new(0, pad.Size.Y / 2 + rootHeight + 0.1, 0)
	local look = pad.CFrame.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude < 1e-3 then
		flat = Vector3.new(0, 0, 1)
	end
	return CFrame.lookAt(top, top + flat.Unit)
end

local scheduleRespawn: (player: Player, delay: number) -> ()

local function setupCharacter(player: Player, character: Model)
	liveCharacter[player] = character
	LifeIds.Assign(character)

	-- Spawn protection: invisible ForceField (WeaponService skips ForceField victims).
	local shield = Instance.new("ForceField")
	shield.Visible = false
	shield.Parent = character
	task.delay(MatchConfig.SpawnProtection, function()
		if shield.Parent then
			shield:Destroy()
		end
	end)

	local root = character:WaitForChild("HumanoidRootPart", 5) :: BasePart?
	local humanoid = character:WaitForChild("Humanoid", 5) :: Humanoid?
	if player.Character ~= character then
		return
	end
	if not root or not humanoid then
		-- Broken character: never leave the player dead with CharacterAutoLoads off.
		warn(`[Karton] MatchService: character for {player.Name} incomplete, respawning`)
		liveCharacter[player] = nil
		scheduleRespawn(player, 1)
		return
	end

	-- Connect the respawn hook first so no later step can skip it.
	humanoid.Died:Once(function()
		-- Ignore characters this service already replaced (round reset, rejoin).
		if liveCharacter[player] ~= character then
			return
		end
		liveCharacter[player] = nil
		scheduleRespawn(player, GameModeService.RespawnTime())
	end)

	local pad = pickPad(player)
	if pad then
		reservedPads[pad] = os.clock()
		local target = padCFrame(pad, character)
		character:PivotTo(target)
		root.AssemblyLinearVelocity = Vector3.zero
		-- Roblox can still place a fresh character after CharacterAdded; re-pivot once if it moved.
		RunService.Heartbeat:Wait()
		if player.Character == character and (root.Position - target.Position).Magnitude > 6 then
			character:PivotTo(target)
			root.AssemblyLinearVelocity = Vector3.zero
		end
	end

	WeaponService.Equip(player, MatchConfig.StartingWeapon)
end

-- The only place that calls LoadCharacter.
local function spawnNow(player: Player)
	if loading[player] or player.Parent ~= Players then
		return
	end
	respawnToken[player] = (respawnToken[player] or 0) + 1 -- cancel any pending timer
	loading[player] = true
	liveCharacter[player] = nil -- the old character (if any) no longer schedules respawns
	local ok, err = pcall(function()
		local desc = lookCache[player]
		if not desc then
			local base: HumanoidDescription? = nil
			if CharacterLook.UseAvatarLook and player.UserId > 0 then
				local okBase, result = pcall(function()
					return Players:GetHumanoidDescriptionFromUserId(player.UserId)
				end)
				base = if okBase then result else nil
			end
			desc = CharacterLook.Describe(base)
			lookCache[player] = desc
		end
		if player.Parent ~= Players then
			return
		end
		player:LoadCharacterWithHumanoidDescription((desc :: HumanoidDescription):Clone())
	end)
	loading[player] = nil
	if not ok then
		warn(`[Karton] MatchService: LoadCharacter failed for {player.Name}: {err}`)
		scheduleRespawn(player, 1) -- retry
	end
end

scheduleRespawn = function(player: Player, delay: number)
	local token = (respawnToken[player] or 0) + 1
	respawnToken[player] = token
	task.delay(delay, function()
		if respawnToken[player] == token and present[player] then
			spawnNow(player)
		end
	end)
end

-- force = respawn everyone (round reset); otherwise only players with no living character.
local function respawnAll(force: boolean)
	for player in present do
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local alive = humanoid ~= nil and humanoid.Health > 0
		if force or not alive then
			if not loading[player] then
				task.spawn(spawnNow, player)
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Round reset

local function resetRound(respawn: boolean)
	WeaponService.SetCombatEnabled(false)
	WeaponService.ResetLedger()
	EconomyService.ResetLedger()
	DestructionService.ResetAll()
	RoundScores.Reset(scores)
	for player in present do
		MovementService.ClearCredit(player, "RoundReset")
	end
	table.clear(reservedPads)
	respawnAll(respawn)
	MatchService.RoundReset:Fire(MatchService.Round)
end

-- Waits up to `seconds`, returning early (false) if `abort()` becomes true.
local function waitUnless(seconds: number, abort: () -> boolean): boolean
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
		if abort() then
			return false
		end
		task.wait(math.min(MatchConfig.PollInterval, deadline - os.clock()))
	end
	return not abort()
end

local function tooFew(): boolean
	return playerCount() < MatchConfig.MinPlayersForRound
end

local function runPractice(fromRound: boolean)
	GameModeService.SetupMode(GameModeService.Practice())
	-- Coming back from a round: clean reset and respawn. At boot: only spawn who is not spawned yet.
	resetRound(fromRound)
	setPhase("Practice", 0)
	WeaponService.SetCombatEnabled(true)
	while tooFew() do
		task.wait(MatchConfig.PollInterval)
	end
end

-- Returns true if the round finished normally (go to the next round), false if players dropped.
local function runRound(): boolean
	local mode = GameModeService.PickNextMode()
	GameModeService.SetupMode(mode)
	MatchService.Round += 1
	resetRound(true)
	setPhase("Starting", MatchConfig.StartingTime)
	if not waitUnless(MatchConfig.StartingTime, tooFew) then
		return false
	end

	setPhase("InProgress", mode.TimeLimit)
	WeaponService.SetCombatEnabled(true)
	local startedAt = os.clock()
	local outcome: RoundRules.Outcome = "Continue"
	while outcome == "Continue" do
		task.wait(MatchConfig.PollInterval)
		outcome = RoundRules.Check(
			scores.kills,
			mode.ScoreToWin,
			os.clock() - startedAt,
			mode.TimeLimit,
			playerCount(),
			MatchConfig.MinPlayersForRound
		)
	end
	WeaponService.SetCombatEnabled(false)
	if outcome == "NotEnoughPlayers" then
		return false
	end

	local winnerId, best, tie = RoundRules.Winner(scores.kills)
	local winner = if winnerId then Players:GetPlayerByUserId(winnerId) else nil
	endInfo = {
		Reason = outcome,
		Winner = if winner then winner.Name else nil,
		WinnerUserId = winnerId,
		WinnerScore = best,
		Tie = tie,
	}
	setPhase("Ending", MatchConfig.EndingTime)
	waitUnless(MatchConfig.EndingTime, tooFew)
	return true
end

--------------------------------------------------------------------------------------------------
-- Players

local function onCharacterAdded(player: Player, character: Model)
	task.spawn(setupCharacter, player, character)
end

local function onPlayerAdded(player: Player)
	if present[player] then
		return
	end
	present[player] = true
	GameModeService.ApplyToPlayer(player)
	player.CharacterAdded:Connect(function(character)
		onCharacterAdded(player, character)
	end)
	if started then
		stateEvent:FireClient(player, MatchService.Phase, buildExtra()) -- late join
	end
	if player.Character then
		onCharacterAdded(player, player.Character) -- adopt a character that loaded before we did
	else
		task.spawn(spawnNow, player) -- instant spawn, no waiting screen
	end
end

local function onPlayerRemoving(player: Player)
	present[player] = nil
	loading[player] = nil
	respawnToken[player] = nil -- pending timers see a mismatched token and do nothing
	liveCharacter[player] = nil
	lookCache[player] = nil
	if scores.kills[player.UserId] ~= nil then
		RoundScores.Remove(scores, player.UserId)
		if started then
			broadcast()
		end
	end
end

-- Competitive kill scoring: EconomyService already deduplicated and decided practice vs competitive.
local function onAwarded(record: Types.EliminationRecord, summary: Types.RewardSummary)
	if summary.Practice or MatchService.Phase ~= "InProgress" then
		return
	end
	if not present[record.Killer] then
		return
	end
	RoundScores.AddKill(scores, record.Killer.UserId)
	broadcast()
end

--------------------------------------------------------------------------------------------------

function MatchService.Init(registry)
	GameModeService = registry.GameModeService
	WeaponService = registry.WeaponService
	EconomyService = registry.EconomyService
	MovementService = registry.MovementService
	DestructionService = registry.DestructionService
	ArenaService = registry.ArenaService
	stateEvent = Net.Event("MatchState")
	Players.CharacterAutoLoads = false
	GameModeService.Current = GameModeService.Practice()
end

function MatchService.Start()
	EconomyService.Awarded:Connect(onAwarded)
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	for _, player in Players:GetPlayers() do
		onPlayerAdded(player)
	end
	started = true

	local fromRound = false
	while true do
		if tooFew() then
			runPractice(fromRound)
			fromRound = false
		else
			runRound() -- next iteration: another round, or Practice if a player left
			fromRound = true
		end
	end
end

-- Current scores, keyed by UserId (read-only use).
function MatchService.GetScores(): { [number]: number }
	return scores.kills
end

return MatchService
