--!strict
--[[
	Types shared between server and client. Keep data shapes here so systems stay interconnected
	without depending on each other's internals.
]]

export type TeamId = "Friendly" | "Opponent" | "None"

export type WeaponPackId = "Conventional" | "Explosive" | "Magical" | "SciFi"

export type FireMode = "Auto" | "Semi" | "Burst" | "Charge" | "Projectile"

export type WeaponDef = {
	Id: string,
	DisplayName: string,
	Pack: WeaponPackId,
	FireMode: FireMode,
	Damage: number,
	HeadshotMultiplier: number,
	FireRate: number, -- shots per second
	MagazineSize: number,
	ReloadTime: number, -- seconds
	Range: number, -- studs
	Spread: number, -- degrees
	ProjectileSpeed: number?, -- studs/s, nil = hitscan
	ExplosionRadius: number?, -- studs, nil = no explosion
}

export type GameModeDef = {
	Id: string,
	DisplayName: string,
	Teams: boolean,
	ScoreToWin: number,
	TimeLimit: number, -- seconds
	RespawnTime: number, -- seconds
	MinPlayers: number,
}

export type MatchEventDef = {
	Id: string,
	DisplayName: string,
	Duration: number, -- seconds
	Weight: number, -- relative chance of being picked
}

export type UltimateDef = {
	Id: string,
	Sin: string,
	DisplayName: string,
	Description: string,
	Duration: number, -- seconds the boost lasts
}

export type MatchPhase = "Intermission" | "Starting" | "InProgress" | "Ending"

return {}
