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
	-- Weapons
	"FireWeapon", -- client -> server: shot request (origin, direction, weapon id, client time)
	"HitConfirmed", -- server -> client: hitmarker / kill feedback
	-- Movement
	"MovementState", -- client -> server: sprint/slide/wallrun/grapple state for replication & anti-cheat
	"GrappleRequest", -- client -> server
	-- Match flow
	"MatchState", -- server -> clients: phase changes, timers, scores
	"MatchEvent", -- server -> clients: random mid-match event started/ended
	-- Ultimates (Seven Cardinal Sins)
	"SelectUltimate", -- client -> server
	"ActivateUltimate", -- client -> server
	"UltimateState", -- server -> clients: shared countdown + activations
	-- Economy / trickshots
	"RewardPopup", -- server -> client: money, multiplier, trickshot name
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
