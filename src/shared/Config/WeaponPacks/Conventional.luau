--!strict
local Types = require(script.Parent.Parent.Parent.Types)

-- Placeholder weapons so the pipeline has data to work with. Stats are not balanced.
return {
	{
		Id = "Rifle",
		DisplayName = "Rifle",
		Pack = "Conventional",
		FireMode = "Auto",
		Damage = 25,
		HeadshotMultiplier = 2,
		FireRate = 10,
		MagazineSize = 30,
		ReloadTime = 1.8,
		Range = 500,
		Spread = 1,
	},
	{
		Id = "Sniper",
		DisplayName = "Sniper",
		Pack = "Conventional",
		FireMode = "Semi",
		Damage = 90,
		HeadshotMultiplier = 2.5,
		FireRate = 1,
		MagazineSize = 5,
		ReloadTime = 2.5,
		Range = 1500,
		Spread = 0,
	},
} :: { Types.WeaponDef }
