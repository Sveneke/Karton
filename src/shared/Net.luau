--!strict
--[[
	Net

	Single place that declares every RemoteEvent / RemoteFunction the game uses.
	The server creates them on startup; clients wait for them.

	Usage (server):  Net.Event("FireWeapon").OnServerEvent:Connect(...)
	Usage (client):  Net.Event("FireWeapon"):FireServer(...)

	To add a remote: add its name to EVENTS or FUNCTIONS below.
	Never trust anything a client sends: validate on the server.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local EVENTS = {
	-- Weapons (owner: karton-combat)
	"FireWeapon", -- client -> server: (weaponId, origin: Vector3, direction: Vector3, shotId: number)
	"ReloadWeapon", -- client -> server: (weaponId)
	"WeaponState", -- server -> owner: { WeaponId, Ammo, MagazineSize, Reloading } authoritative correction
	"HitConfirmed", -- server -> shooter: { Damage, Headshot, Kill, Target: "Player" | "Practice" | "Destructible" }
	"ShotReplicate", -- server -> other clients: (shooter: Player, origin: Vector3, hitPoint: Vector3)
	-- Movement (owner: karton-movement)
	"MovementState", -- client -> server: (state: Types.MoveState), throttled, cosmetic replication only
	"GrappleState", -- client -> server: (report: Types.GrappleReport, anchor: BasePart?, point: Vector3?)
	"GrappleRequest", -- reserved (skeleton), unused in Build 01
	-- Match flow (owner: karton-match)
	"MatchState", -- server -> clients: (phase: Types.MatchPhase, extra: { Duration, Mode, Round, Scores })
	"EliminationFeed", -- server -> clients: { Killer: string, Victim: string, Headshot, Title }
	"MatchEvent", -- server -> clients: random mid-match event started/ended
	-- Ultimates (Seven Cardinal Sins), later builds
	"SelectUltimate", -- client -> server
	"ActivateUltimate", -- client -> server
	"UltimateState", -- server -> clients: shared countdown + activations
	-- Economy / trickshots (owner: karton-match)
	"RewardPopup", -- server -> killer: Types.RewardSummary, exactly once per elimination
}

local FUNCTIONS = {
	"GetLoadout",
}

local FOLDER_NAME = "Remotes"

local Net = {}

local folder: Folder

local function getFolder(): Folder
	if folder then
		return folder
	end
	if RunService:IsServer() then
		local existing = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
		if existing then
			folder = existing :: Folder
		else
			local f = Instance.new("Folder")
			f.Name = FOLDER_NAME
			f.Parent = ReplicatedStorage
			folder = f
		end
	else
		folder = ReplicatedStorage:WaitForChild(FOLDER_NAME) :: Folder
	end
	return folder
end

-- Server only: create all declared remotes. Called once by the server bootstrap.
function Net.Setup()
	assert(RunService:IsServer(), "Net.Setup is server-only")
	local f = getFolder()
	for _, name in EVENTS do
		if not f:FindFirstChild(name) then
			local remote = Instance.new("RemoteEvent")
			remote.Name = name
			remote.Parent = f
		end
	end
	for _, name in FUNCTIONS do
		if not f:FindFirstChild(name) then
			local remote = Instance.new("RemoteFunction")
			remote.Name = name
			remote.Parent = f
		end
	end
end

function Net.Event(name: string): RemoteEvent
	assert(table.find(EVENTS, name), `Unknown RemoteEvent "{name}" (declare it in Net.luau)`)
	local f = getFolder()
	if RunService:IsServer() then
		return f:FindFirstChild(name) :: RemoteEvent
	end
	return f:WaitForChild(name) :: RemoteEvent
end

function Net.Function(name: string): RemoteFunction
	assert(table.find(FUNCTIONS, name), `Unknown RemoteFunction "{name}" (declare it in Net.luau)`)
	local f = getFolder()
	if RunService:IsServer() then
		return f:FindFirstChild(name) :: RemoteFunction
	end
	return f:WaitForChild(name) :: RemoteFunction
end

return Net
