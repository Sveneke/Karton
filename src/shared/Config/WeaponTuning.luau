--!strict
--[[
	WeaponTuning (owner: karton-combat)

	Per-weapon behavior that does not belong in Types.WeaponDef: which fire model runs the weapon,
	visual extras and the server's anti-cheat tolerances. Every number here is a TEMP test value.

	Fire models: WeaponService and WeaponController look up a handler by `FireModel`. Only "Hitscan"
	exists in Build 01. Explosive / magic / sci-fi weapons add their own model name (for example
	"Projectile", "Beam", "Charge") plus a handler on both sides, without changing the rifle path.

	Requirements for karton-characters (rifle model and viewmodel):
	- Build the rifle from Luau, every part Cosmetic (Tags.Cosmetic, CanQuery/CanCollide/CanTouch false,
	  Massless). Shots never hit the rifle or the shoulder arm.
	- Put an Attachment named `MuzzleAttachmentName` at the barrel tip and one named `GripAttachmentName`
	  on the pistol grip (right hand). Viewmodel: expose ViewmodelController.GetMuzzleWorldPosition().
	- Keep the third-person muzzle roughly at `ServerMuzzleOffset` from the Head (right, down, forward),
	  because the server checks that this point is not inside a wall.
	- Practice targets and characters: the head part must be named "Head" (headshots use the part name).
]]

export type FireModel = "Hitscan"

export type Tuning = {
	FireModel: FireModel,
	-- Visuals (client only)
	TracerColor: Color3,
	TracerWidth: number, -- studs
	TracerLifetime: number, -- seconds
	FlashColor: Color3,
	FlashLifetime: number, -- seconds
	-- Fallback muzzle position relative to the camera when no viewmodel exists: right, down, forward
	CameraMuzzleOffset: Vector3,
	-- Server firing geometry relative to the Head, in the aim frame: right, down, forward (TEMP)
	ServerMuzzleOffset: Vector3,
	-- Burst allowance for the server cadence token bucket (shots), and the rate slack (1.1 = +10%)
	CadenceBurst: number,
	CadenceSlack: number,
}

local WeaponTuning = {
	MuzzleAttachmentName = "Muzzle",
	GripAttachmentName = "Grip",

	-- Server validation (TEMP): claimed camera origin must be within Base + speed * PerSpeed of the Head.
	OriginToleranceBase = 6,
	OriginTolerancePerSpeed = 0.1,
	-- Direction must be unit length within this tolerance.
	DirectionTolerance = 0.1,
	-- Shots arriving this long before the server reload timer ends complete the reload (latency, TEMP).
	ReloadGrace = 0.2,
	-- The head ray must hit something at least this much closer than the aim point to count as cover.
	CoverEpsilon = 0.25,
}

local DEFAULT: Tuning = {
	FireModel = "Hitscan",
	TracerColor = Color3.fromRGB(255, 214, 120),
	TracerWidth = 0.08,
	TracerLifetime = 0.06,
	FlashColor = Color3.fromRGB(255, 190, 90),
	FlashLifetime = 0.04,
	CameraMuzzleOffset = Vector3.new(0.6, 0.5, 1.4),
	ServerMuzzleOffset = Vector3.new(0.3, 0.55, 1.75), -- Build 02: matches the shouldered third-person rifle
	CadenceBurst = 3,
	CadenceSlack = 1.1,
}

local BY_WEAPON: { [string]: Tuning } = {
	-- Rifle: warm orange-white tracer, TEMP values.
	Rifle = DEFAULT,
}

function WeaponTuning.For(weaponId: string): Tuning
	return BY_WEAPON[weaponId] or DEFAULT
end

return WeaponTuning
