--!strict
--[[
	EconomyService (karton-match): the single payout owner.

	Listens to WeaponService.Eliminated (already once per LifeId) and guards again with its own
	EliminationLedger, so one victim life can never pay twice. Movement evidence is read immediately
	(Signal:Fire runs this handler synchronously until it yields), turned into an itemized payout by
	Shared.Rules.RewardRules, added to ONE in-memory balance and sent once to the killer.

	Practice money and competitive money are two separate tables. A kill is practice when the victim is
	the practice target or the match is not InProgress; practice kills never reach MatchService scores.
	Money is in memory only (Build 01): kept across rounds, dropped when the player leaves.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Signal = require(Shared.Util.Signal)
local Types = require(Shared.Types)
local Economy = require(Shared.Config.Economy)
local RewardRules = require(Shared.Rules.RewardRules)
local EliminationLedger = require(Shared.Rules.EliminationLedger)

local EconomyService = {
	Priority = 45,
	-- Fired once per paid elimination, after the money was added. MatchService scores from this.
	Awarded = Signal.new() :: Signal.Signal<Types.EliminationRecord, Types.RewardSummary>,
}

local WeaponService
local MovementService
local MatchService

local ledger = EliminationLedger.new()
local competitive: { [Player]: number } = {}
local practice: { [Player]: number } = {}

local rewardEvent: RemoteEvent
local feedEvent: RemoteEvent

local SHOW_LEADERSTATS = true -- TEMP: competitive cash on the player list

local function setLeaderstat(player: Player, amount: number)
	if not SHOW_LEADERSTATS then
		return
	end
	local stats = player:FindFirstChild("leaderstats")
	if not stats then
		stats = Instance.new("Folder")
		stats.Name = "leaderstats"
		stats.Parent = player
	end
	local cash = (stats :: Instance):FindFirstChild("Cash") :: IntValue?
	if not cash then
		local v = Instance.new("IntValue")
		v.Name = "Cash"
		v.Parent = stats
		cash = v
	end
	(cash :: IntValue).Value = amount
end

local function onEliminated(record: Types.EliminationRecord)
	-- Second guard: one payout per victim life even if a duplicate record ever arrives.
	if not EliminationLedger.Claim(ledger, record.LifeId) then
		return
	end
	local killer = record.Killer
	if typeof(killer) ~= "Instance" or not killer:IsA("Player") or killer.Parent ~= Players then
		return -- killer left: the life is claimed, nobody is paid
	end

	-- Evidence first, before anything can yield.
	local evidence = MovementService.GetKillEvidence(killer)
	local isPractice = record.IsPractice or MatchService.Phase ~= "InProgress"

	local result = RewardRules.Compute({
		LifeId = record.LifeId,
		Headshot = record.Headshot,
		Airborne = evidence.Airborne,
		GrappleRelease = evidence.GrappleRelease,
		Practice = isPractice,
	}, Economy)

	local book = if isPractice then practice else competitive
	local balance = (book[killer] or 0) + result.Total
	book[killer] = balance
	if not isPractice then
		setLeaderstat(killer, balance)
	end

	local lines: { Types.RewardLine } = {}
	for _, line in result.Lines do
		table.insert(
			lines,
			{ Id = line.Id, Label = line.Label, Amount = line.Amount, Multiplier = line.Multiplier }
		)
	end
	local summary: Types.RewardSummary = {
		LifeId = result.LifeId,
		Lines = lines,
		Total = result.Total,
		Title = result.Title,
		Practice = isPractice,
		Balance = balance,
	}

	rewardEvent:FireClient(killer, summary)
	local victimPlayer = record.VictimPlayer
	feedEvent:FireAllClients({
		Killer = killer.Name,
		Victim = if victimPlayer then victimPlayer.Name else "Practice Target",
		Headshot = record.Headshot,
		Title = result.Title,
		Practice = isPractice,
	})
	EconomyService.Awarded:Fire(record, summary)
end

function EconomyService.Init(registry)
	WeaponService = registry.WeaponService
	MovementService = registry.MovementService
	MatchService = registry.MatchService
	rewardEvent = Net.Event("RewardPopup")
	feedEvent = Net.Event("EliminationFeed")
end

function EconomyService.Start()
	WeaponService.Eliminated:Connect(onEliminated)
	Players.PlayerAdded:Connect(function(player)
		competitive[player] = 0
		practice[player] = 0
		setLeaderstat(player, 0)
	end)
	for _, player in Players:GetPlayers() do
		competitive[player] = competitive[player] or 0
		practice[player] = practice[player] or 0
		setLeaderstat(player, competitive[player])
	end
	Players.PlayerRemoving:Connect(function(player)
		competitive[player] = nil
		practice[player] = nil
	end)
end

-- Round reset (MatchService). LifeIds stay unique; this only bounds memory.
function EconomyService.ResetLedger()
	EliminationLedger.Reset(ledger)
end

function EconomyService.Get(player: Player): number
	return competitive[player] or 0
end

function EconomyService.GetPractice(player: Player): number
	return practice[player] or 0
end

return EconomyService
