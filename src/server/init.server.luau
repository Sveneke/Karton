--!strict
-- Server entry point. Creates remotes, then loads every Service in ./Services.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Loader = require(Shared.Loader)
local Net = require(Shared.Net)

Net.Setup()
Loader.LoadFolder(script:WaitForChild("Services"), "Server")
