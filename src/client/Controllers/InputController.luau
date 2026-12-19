--!strict
--[[
	InputController (lead-owned)

	The one owner of input bindings. Maps Shared.Config.Controls to named actions and exposes them
	as signals. Everything else (movement, weapon) listens here instead of binding keys itself.

	  InputController.ActionBegan:Connect(function(action: string) ... end)
	  InputController.ActionEnded:Connect(function(action: string) ... end)
	  InputController.IsDown(action) -> boolean

	- Bound once at Start; never rebinds on respawn.
	- Input already consumed by chat, menus or a focused TextBox does not start an action
	  (except Jump, see PASS_THROUGH_PROCESSED; a focused TextBox blocks everything).
	- An action ends when its last held input is released, even if that release was "processed",
	  and every held action ends when the window loses focus, so nothing gets stuck down.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Controls = require(Shared.Config.Controls)
local Signal = require(Shared.Util.Signal)

local InputController = {
	Priority = 1,
	ActionBegan = Signal.new() :: Signal.Signal<string>,
	ActionEnded = Signal.new() :: Signal.Signal<string>,
}

-- Actions that still start when the input was "processed". Roblox's default control script binds
-- Space (and shift-lock binds LeftShift) through ContextActionService, which marks them processed,
-- so Jump and Sprint must pass through.
-- A focused TextBox (chat) still blocks everything.
local PASS_THROUGH_PROCESSED: { [string]: boolean } = { Jump = true, Sprint = true }

-- binding -> list of actions using it
local byBinding: { [any]: { string } } = {}
-- action -> set of bindings currently held
local held: { [string]: { [any]: boolean } } = {}

local function bindingOf(input: InputObject): any
	if input.UserInputType == Enum.UserInputType.Keyboard then
		return input.KeyCode
	end
	return input.UserInputType
end

local function isDown(action: string): boolean
	local set = held[action]
	return set ~= nil and next(set) ~= nil
end

function InputController.IsDown(action: string): boolean
	return isDown(action)
end

local function press(binding: any, processed: boolean)
	local actions = byBinding[binding]
	if not actions then
		return
	end
	for _, action in actions do
		if processed and not PASS_THROUGH_PROCESSED[action] then
			continue
		end
		local wasDown = isDown(action)
		held[action][binding] = true
		if not wasDown then
			InputController.ActionBegan:Fire(action)
		end
	end
end

local function release(binding: any)
	local actions = byBinding[binding]
	if not actions then
		return
	end
	for _, action in actions do
		local set = held[action]
		if set[binding] then
			set[binding] = nil
			if not isDown(action) then
				InputController.ActionEnded:Fire(action)
			end
		end
	end
end

function InputController.ReleaseAll()
	for action, set in held do
		if next(set) ~= nil then
			table.clear(set)
			InputController.ActionEnded:Fire(action)
		end
	end
end

function InputController.Init(_registry)
	for action, bindings in Controls do
		held[action] = {}
		for _, binding in bindings do
			byBinding[binding] = byBinding[binding] or {}
			table.insert(byBinding[binding], action)
		end
	end
end

function InputController.Start()
	UserInputService.InputBegan:Connect(function(input, processed)
		if UserInputService:GetFocusedTextBox() then
			return
		end
		press(bindingOf(input), processed)
	end)
	UserInputService.InputEnded:Connect(function(input)
		release(bindingOf(input))
	end)
	UserInputService.WindowFocusReleased:Connect(InputController.ReleaseAll)
	UserInputService.TextBoxFocused:Connect(function()
		InputController.ReleaseAll()
	end)
end

return InputController
