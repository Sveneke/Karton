--!strict
local Types = require(script.Parent.Parent.Parent.Types)

-- Placeholder weapons so the pipeline has data to work with. Stats are not balanced.
return {
	{
		-- Build 01 automatic rifle. All stats TEMP (provisional): 3 body hits or 2 head hits on 100 HP.
		Id = "Rifle",
		DisplayName = "Rifle",
		Pack = "Conventional",
		FireMode = "Auto",
		Damage = 34, -- TEMP
		HeadshotMultiplier = 2, -- TEMP
		FireRate = 10, -- TEMP shots per second
		MagazineSize = 24, -- TEMP
		ReloadTime = 1.6, -- TEMP seconds
		Range = 500, -- TEMP studs
		Spread = 0, -- TEMP: 0 so shots land on the reticle; any later spread must be seeded server-side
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
