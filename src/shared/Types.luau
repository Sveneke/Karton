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

export type MatchPhase = "Practice" | "Intermission" | "Starting" | "InProgress" | "Ending"

-- Movement (client MovementController is the source; replicated as attributes for visuals only)
export type MoveState = "Ground" | "Sprint" | "Slide" | "Air" | "WallRun" | "Grapple"

export type GrapplePhase = "Idle" | "Deploying" | "Attached" | "Retracting"

-- Client -> server "GrappleState" payload kinds
export type GrappleReport = "Attach" | "Release"

-- Why a pull ended (client side; sent with Release for diagnostics only)
export type GrappleEndReason = "Released" | "Timeout" | "LostAnchor" | "Died" | "Recovered" | "RoundReset"

-- Server: produced exactly once per victim life by WeaponService, consumed by match/rewards.
export type EliminationRecord = {
	Killer: Player,
	Victim: Model,
	VictimPlayer: Player?, -- nil for the practice target
	LifeId: number,
	WeaponId: string,
	Headshot: boolean, -- the killing hit was a head hit
	Distance: number, -- studs, firing position to hit point
	Time: number, -- workspace:GetServerTimeNow()
	IsPractice: boolean,
}

-- Server-verified movement evidence for one kill (MovementService.GetKillEvidence).
export type KillEvidence = {
	Airborne: boolean, -- server raycast: shooter not standing on anything
	GrappleRelease: boolean, -- a validated grapple release is still credited (not landed, not expired, not died)
	SinceRelease: number?, -- seconds since that release
}

-- One line of an itemized reward. Amount lines add cash; Multiplier lines multiply the subtotal.
export type RewardLine = {
	Id: string,
	Label: string,
	Amount: number?,
	Multiplier: number?,
}

-- Server -> killer "RewardPopup" payload. Exactly one per elimination.
export type RewardSummary = {
	LifeId: number,
	Lines: { RewardLine },
	Total: number,
	Title: string?, -- e.g. the grapple-release joke banner; presentation decides how to show it
	Practice: boolean,
	Balance: number, -- the balance this award went into (practice or competitive)
}

return {}
