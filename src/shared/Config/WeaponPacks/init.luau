--!strict
local Types = require(script.Parent.Parent.Types)

-- Collects every weapon from every pack into one lookup by weapon id.
-- Add a pack by creating a sibling ModuleScript that returns { WeaponDef }.

local Weapons: { [string]: Types.WeaponDef } = {}

for _, pack in script:GetChildren() do
	if pack:IsA("ModuleScript") then
		local defs = require(pack) :: { Types.WeaponDef }
		for _, def in defs do
			assert(Weapons[def.Id] == nil, `Duplicate weapon id {def.Id}`)
			Weapons[def.Id] = def
		end
	end
end

return Weapons
