--!strict
--[[
	Loader

	Tiny module lifecycle used by both the server (Services) and the client (Controllers).

	Every ModuleScript in the given folder is required and registered by name. Then:
	  1. `Init(registry)` is called on every module, in order of `Priority` (lower first).
	     Use it to set up state and grab references to other modules. Do not yield here.
	  2. `Start()` is called on every module in its own thread. Connect events and start loops here.

	A module can reach any other module through the registry passed to Init:
		function MyService.Init(registry)
			WeaponService = registry.WeaponService
		end
]]

export type Module = {
	Priority: number?,
	Init: ((registry: { [string]: any }) -> ())?,
	Start: (() -> ())?,
	[any]: any,
}

local Loader = {}

function Loader.LoadFolder(folder: Instance, label: string): { [string]: any }
	local registry: { [string]: any } = {}
	local ordered: { { name: string, module: Module } } = {}

	for _, child in folder:GetChildren() do
		if child:IsA("ModuleScript") then
			local ok, result = pcall(require, child)
			if not ok then
				warn(`[Karton] {label} failed to load {child.Name}: {result}`)
				continue
			end
			registry[child.Name] = result
			table.insert(ordered, { name = child.Name, module = result :: Module })
		end
	end

	table.sort(ordered, function(a, b)
		local pa = a.module.Priority or 100
		local pb = b.module.Priority or 100
		if pa == pb then
			return a.name < b.name
		end
		return pa < pb
	end)

	for _, entry in ordered do
		local init = entry.module.Init
		if init then
			local ok, err = pcall(init, registry)
			if not ok then
				warn(`[Karton] {label} {entry.name}.Init errored: {err}`)
			end
		end
	end

	for _, entry in ordered do
		local start = entry.module.Start
		if start then
			task.spawn(function()
				local ok, err = pcall(start)
				if not ok then
					warn(`[Karton] {label} {entry.name}.Start errored: {err}`)
				end
			end)
		end
	end

	print(`[Karton] {label}: loaded {#ordered} modules`)
	return registry
end

return Loader
