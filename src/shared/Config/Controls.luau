--!strict
--[[
	Controls

	First-pass PC bindings (Build 01 test defaults, rebindable here). Every action can have several
	inputs; all of them go through the same action, so cooldowns are shared.
	Read by InputController only. Other systems listen to InputController actions.
]]

export type Binding = Enum.KeyCode | Enum.UserInputType

local Controls: { [string]: { Binding } } = {
	Sprint = { Enum.KeyCode.LeftShift }, -- hold
	Slide = { Enum.KeyCode.C },
	Jump = { Enum.KeyCode.Space }, -- jump / wall jump (Roblox's own jump also still works)
	Grapple = { Enum.KeyCode.Q, Enum.UserInputType.MouseButton2 }, -- hold to pull, release to detach
	Fire = { Enum.UserInputType.MouseButton1 }, -- hold for automatic fire
	Reload = { Enum.KeyCode.R },
}

return Controls
