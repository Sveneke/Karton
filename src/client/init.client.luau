--!strict
-- Client entry point. Loads every Controller in ./Controllers.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Loader = require(Shared.Loader)

Loader.LoadFolder(script:WaitForChild("Controllers"), "Client")
