--!strict
--[[
	Arena config (karton-world). Pure data: ArenaService builds every part listed here at server start.

	Every number is TEMP / provisional until playtesting. To revise the layout, edit the named constants
	in `G` (most parts are derived from them) or the `Parts` list. Coordinates are LOCAL studs relative to
	`Origin`; floor top is local y = 0. +Z is "north" (toward the practice target).

	Top-down sketch (north up, x = -40 .. 40):

	   z=112 +-------------------------------------+
	         |               [target]               |   hall + firing lane (lane strip x -12..12)
	         |   cover        lane         gantry*  |   * = grapple anchor hanging at z = 50
	   z=30  |                 |  |   +---- landing |
	         | low route exit  |  |cw |   PIT      W|   W = wallrun wall (x 38..40, z -38..2)
	   z=0   |  |    |  lane   |  |   |            W|   cw = catwalk back to the B side
	         |  |beam| pocket  |  |   |            W|
	  z=-32  |  | [P]|<- panel |  |   +--- ledge --+|   ledge top y = 8, slide beam on it
	  z=-40  |  |    +---------+  |    ramp         |
	         |  | low  divider    |                 |
	  z=-76  |  A cover           B cover           |
	  z=-96  +--A pads----------------------B pads--+
]]

local Arena = {}

-- World placement (TEMP: high above the Studio place's Baseplate at y ~ 0 so nothing collides).
Arena.Origin = Vector3.new(0, 200, 0)
-- Fall recovery triggers when a HumanoidRootPart goes below Origin.Y - FallDepth.
Arena.FallDepth = 40
Arena.FolderName = "KartonArena"

-- Destruction (TEMP values)
Arena.PanelHealth = 100
Arena.PracticeAutoResetSeconds = 8 -- solo practice only: a broken panel restores itself after this
Arena.Debris = {
	PiecesPerBreak = 8, -- hard cap per broken part
	MaxLive = 24, -- hard cap across the whole server; extra pieces are simply not spawned
	Lifetime = 2.5, -- seconds before Debris removes a piece (must stay <= 3)
	Speed = 18, -- initial outward speed of a piece, studs/s
}

-- Key geometry. Re-check the reachability table in the world report when Config/Movement changes.
local G = {
	WallHeight = 16, -- outer and corridor walls: 2.5x a 6.4-stud jump, cannot be jumped over
	HalfWidth = 40, -- interior x = -40 .. 40
	SouthZ = -96,
	NorthZ = 112,

	-- Spawns (two alcoves separated by the divider block)
	DividerHalfWidth = 14, -- divider block x = -14 .. 14
	DividerNorthZ = -40, -- divider runs z = SouthZ .. -40 (blocks every A <-> B sightline)
	SpawnCoverZ = -76, -- alcove cover wall (2 thick, ends here)
	SpawnCoverHeight = 10,
	SpawnRoofY = 12, -- roof over the pads: no plunging fire from the upper route
	SpawnDoorWidth = 8, -- gap in the cover wall next to the divider
	SpawnPadZ = -88,

	-- Low route (west): sprint run-up into a slide-under beam
	LowBeamZ = -30, -- beam spans z = -30 .. -26
	BeamDepth = 4,
	SlideClearance = 3.0, -- studs under the beam: standing R15 (~5) is blocked, a slide (<= 3 tall) fits

	-- Firing lane walls (between low route / lane / catwalk), z = DividerNorthZ .. LaneWallNorthZ
	LaneHalfWidth = 12, -- lane strip x = -12 .. 12 (walls 2 thick outside it)
	LaneWallNorthZ = 0,

	-- Breakable shortcut panel in the lane's west wall (low route -> lane pocket)
	PanelZMin = -38,
	PanelZMax = -32,
	PanelHeight = 10,

	-- Upper route (east)
	CatwalkMaxX = 18, -- walkable strip x = 14 .. 18 alongside the pit, leads back to the B side
	RampStartZ = -74,
	LedgeStartZ = -56,
	LedgeEndZ = -38, -- ledge edge = jump-off point onto the wallrun wall
	LedgeHeight = 8,
	LedgeBeamZ = -50, -- second slide beam on the ledge (z = -50 .. -46) so slide -> wallrun chains

	PitEndZ = 30, -- pit spans z = LedgeEndZ .. PitEndZ (68 long), x = CatwalkMaxX .. 40

	WallRunFaceX = 38, -- inner face of the wallrun wall (wall is x = 38 .. 40)
	WallRunStartZ = -38, -- starts at the ledge edge
	WallRunLength = 40, -- ~1.33 s at SprintSpeed 30 (MaxDuration 1.6 s allows ~48)
	WallRunBottomY = -30, -- extends well below the ledge so a sagging wallrun stays on the wall
	WallRunTopY = 24,

	-- Grapple anchor above and beyond the pit, hanging from a gantry over the landing
	AnchorPosition = Vector3.new(26, 50, 50), -- ~63 studs from the wall end, ~97 from the wall start
	AnchorDiameter = 4,
	GantryZ = 50,
	GantryBeamY = 58,

	TargetPosition = Vector3.new(0, 0, 96), -- practice target stands here, facing south down the lane
}
Arena.Geometry = G

Arena.Colors = {
	Floor = Color3.fromRGB(150, 152, 158),
	LaneFloor = Color3.fromRGB(196, 198, 204),
	Wall = Color3.fromRGB(110, 112, 120),
	OuterWall = Color3.fromRGB(86, 88, 96),
	Divider = Color3.fromRGB(96, 98, 106),
	Ledge = Color3.fromRGB(176, 178, 184),
	Beam = Color3.fromRGB(52, 52, 60),
	BeamStripe = Color3.fromRGB(245, 245, 245),
	Cover = Color3.fromRGB(128, 130, 138),
	SpawnPad = Color3.fromRGB(235, 235, 235),
	SpawnRoof = Color3.fromRGB(70, 72, 80),
	WallRun = Color3.fromRGB(150, 70, 220), -- purple accent: the only wallrun color
	Anchor = Color3.fromRGB(255, 225, 0), -- bright yellow neon (never orange / light blue)
	Gantry = Color3.fromRGB(64, 64, 72),
	Panel = Color3.fromRGB(225, 235, 225),
	Debris = Color3.fromRGB(225, 235, 225),
	TargetMark = Color3.fromRGB(245, 245, 245),
}

export type Role =
	"Floor"
	| "Wall"
	| "WallRun"
	| "GrappleAnchor"
	| "Destructible"
	| "Spawn"
	| "TargetSpawn"
	| "Cosmetic"

export type PartSpec = {
	Name: string,
	Role: Role,
	Color: Color3,
	Material: Enum.Material?,
	Transparency: number?,
	Shape: ("Block" | "Ball")?,
	-- Axis-aligned box (local): either Min/Max ...
	Min: Vector3?,
	Max: Vector3?,
	-- ... or a sloped slab (Ramp): top-surface centerline from From to To, Width wide.
	From: Vector3?,
	To: Vector3?,
	Width: number?,
	-- Facing for Spawn / TargetSpawn (local direction for the part's LookVector)
	Facing: Vector3?,
	SpawnGroup: string?,
	Health: number?,
}

local parts: { PartSpec } = {}

local function box(
	name: string,
	role: Role,
	min: Vector3,
	max: Vector3,
	color: Color3,
	extra: { [string]: any }?
)
	local spec: { [string]: any } = { Name = name, Role = role, Min = min, Max = max, Color = color }
	if extra then
		for k, v in extra do
			spec[k] = v
		end
	end
	table.insert(parts, spec :: any)
end

local C = Arena.Colors
local V = Vector3.new
local H = G.HalfWidth
local WH = G.WallHeight
local D = G.DividerHalfWidth
local L = G.LaneHalfWidth
local CW = G.CatwalkMaxX
local concrete = { Material = Enum.Material.Concrete }
local smooth = { Material = Enum.Material.SmoothPlastic }

-- Floors (top at y = 0). The pit x = CW .. 40, z = LedgeEndZ .. PitEndZ has no floor.
box("FloorSouth", "Floor", V(-H, -2, G.SouthZ), V(H, 0, G.DividerNorthZ), C.Floor, concrete)
box("FloorLowRoute", "Floor", V(-H, -2, G.DividerNorthZ), V(-L, 0, 0), C.Floor, concrete)
box("FloorLane", "Floor", V(-L, -2, G.DividerNorthZ), V(L, 0, G.NorthZ), C.LaneFloor, concrete)
box("FloorCatwalk", "Floor", V(L, -2, G.DividerNorthZ), V(CW, 0, G.PitEndZ), C.Floor, concrete)
box("FloorHallWest", "Floor", V(-H, -2, 0), V(-L, 0, G.NorthZ), C.Floor, concrete)
box("FloorLanding", "Floor", V(L, -2, G.PitEndZ), V(H, 0, G.NorthZ), C.Floor, concrete)

-- Outer walls
box("OuterWest", "Wall", V(-H - 2, -2, G.SouthZ - 2), V(-H, WH, G.NorthZ + 2), C.OuterWall, concrete)
box("OuterEast", "Wall", V(H, -2, G.SouthZ - 2), V(H + 2, WH, G.NorthZ + 2), C.OuterWall, concrete)
box("OuterSouth", "Wall", V(-H, -2, G.SouthZ - 2), V(H, WH, G.SouthZ), C.OuterWall, concrete)
box("OuterNorth", "Wall", V(-H, -2, G.NorthZ), V(H, WH, G.NorthZ + 2), C.OuterWall, concrete)

-- Divider between the two spawn sides
box("Divider", "Wall", V(-D, 0, G.SouthZ), V(D, WH, G.DividerNorthZ), C.Divider, concrete)

-- Spawn A (west) and B (east): roof, cover wall with a door next to the divider, two pads each
local coverZ0 = G.SpawnCoverZ - 2
box(
	"SpawnRoofA",
	"Wall",
	V(-H, G.SpawnRoofY, G.SouthZ),
	V(-D, G.SpawnRoofY + 1, coverZ0),
	C.SpawnRoof,
	smooth
)
box(
	"SpawnCoverA",
	"Wall",
	V(-H, 0, coverZ0),
	V(-D - G.SpawnDoorWidth, G.SpawnCoverHeight, G.SpawnCoverZ),
	C.Cover,
	smooth
)
box("SpawnRoofB", "Wall", V(D, G.SpawnRoofY, G.SouthZ), V(H, G.SpawnRoofY + 1, coverZ0), C.SpawnRoof, smooth)
box(
	"SpawnCoverB",
	"Wall",
	V(D + G.SpawnDoorWidth, 0, coverZ0),
	V(H, G.SpawnCoverHeight, G.SpawnCoverZ),
	C.Cover,
	smooth
)
for i, x in { -36, -28 } do
	box(`SpawnA{i}`, "Spawn", V(x - 3, 0, G.SpawnPadZ - 3), V(x + 3, 0.4, G.SpawnPadZ + 3), C.SpawnPad, {
		Material = Enum.Material.SmoothPlastic,
		Facing = V(0, 0, 1),
		SpawnGroup = "A",
	})
end
for i, x in { 28, 36 } do
	box(`SpawnB{i}`, "Spawn", V(x - 3, 0, G.SpawnPadZ - 3), V(x + 3, 0.4, G.SpawnPadZ + 3), C.SpawnPad, {
		Material = Enum.Material.SmoothPlastic,
		Facing = V(0, 0, 1),
		SpawnGroup = "B",
	})
end

-- Low route: slide beam across the whole corridor (too tall to jump over)
local beamZ1 = G.LowBeamZ + G.BeamDepth
box("LowSlideBeam", "Wall", V(-H, G.SlideClearance, G.LowBeamZ), V(-D, WH, beamZ1), C.Beam, smooth)
box(
	"LowSlideBeamStripe",
	"Cosmetic",
	V(-H, G.SlideClearance - 0.05, G.LowBeamZ - 0.05),
	V(-D, G.SlideClearance + 0.6, G.LowBeamZ + 0.2),
	C.BeamStripe,
	smooth
)

-- Lane walls with the breakable panel opening in the west wall
box("LaneWallWestSouth", "Wall", V(-D, 0, G.DividerNorthZ), V(-L, WH, G.PanelZMin), C.Wall, concrete)
box("LaneWallWestHeader", "Wall", V(-D, G.PanelHeight, G.PanelZMin), V(-L, WH, G.PanelZMax), C.Wall, concrete)
box("LaneWallWestNorth", "Wall", V(-D, 0, G.PanelZMax), V(-L, WH, G.LaneWallNorthZ), C.Wall, concrete)
box("LaneWallEast", "Wall", V(L, 0, G.DividerNorthZ), V(D, WH, G.LaneWallNorthZ), C.Wall, concrete)
box(
	"ShortcutPanel",
	"Destructible",
	V(-D + 0.5, 0, G.PanelZMin),
	V(-L - 0.5, G.PanelHeight, G.PanelZMax),
	C.Panel,
	{
		Material = Enum.Material.Glass,
		Transparency = 0.2,
		Health = Arena.PanelHealth,
	}
)

-- Upper route: ramp -> ledge (with slide beam) -> wallrun wall along the pit
box("Ledge", "Floor", V(CW, 0, G.LedgeStartZ), V(H, G.LedgeHeight, G.LedgeEndZ), C.Ledge, smooth)
local ramp: PartSpec = {
	Name = "Ramp",
	Role = "Floor",
	From = V((CW + H) / 2, 0, G.RampStartZ),
	To = V((CW + H) / 2, G.LedgeHeight, G.LedgeStartZ),
	Width = H - CW,
	Color = C.Ledge,
	Material = Enum.Material.SmoothPlastic,
}
table.insert(parts, ramp)
local ledgeBeamY = G.LedgeHeight + G.SlideClearance
box(
	"LedgeSlideBeam",
	"Wall",
	V(CW, ledgeBeamY, G.LedgeBeamZ),
	V(H, G.WallRunTopY, G.LedgeBeamZ + G.BeamDepth),
	C.Beam,
	smooth
)
box(
	"LedgeSlideBeamStripe",
	"Cosmetic",
	V(CW, ledgeBeamY - 0.05, G.LedgeBeamZ - 0.05),
	V(H, ledgeBeamY + 0.6, G.LedgeBeamZ + 0.2),
	C.BeamStripe,
	smooth
)
box(
	"WallRunWall",
	"WallRun",
	V(G.WallRunFaceX, G.WallRunBottomY, G.WallRunStartZ),
	V(H, G.WallRunTopY, G.WallRunStartZ + G.WallRunLength),
	C.WallRun,
	smooth
)

-- Gantry and grapple anchor
local gz = G.GantryZ
box(
	"GantryPillarWest",
	"Wall",
	V(L + 1, 0, gz - 1),
	V(L + 3, G.GantryBeamY, gz + 1),
	C.Gantry,
	{ Material = Enum.Material.Metal }
)
box(
	"GantryPillarEast",
	"Wall",
	V(H - 2, 0, gz - 1),
	V(H, G.GantryBeamY, gz + 1),
	C.Gantry,
	{ Material = Enum.Material.Metal }
)
box(
	"GantryBeam",
	"Wall",
	V(L + 1, G.GantryBeamY, gz - 1),
	V(H, G.GantryBeamY + 2, gz + 1),
	C.Gantry,
	{ Material = Enum.Material.Metal }
)
local a = G.AnchorPosition
local r = G.AnchorDiameter / 2
box("GrappleAnchor", "GrappleAnchor", a - V(r, r, r), a + V(r, r, r), C.Anchor, {
	Material = Enum.Material.Neon,
	Shape = "Ball",
})
box(
	"GrappleAnchorCable",
	"Cosmetic",
	V(a.X - 0.2, a.Y + r, a.Z - 0.2),
	V(a.X + 0.2, G.GantryBeamY, a.Z + 0.2),
	C.Gantry,
	{ Material = Enum.Material.Metal }
)

-- Hall cover (low blocks, kept off the main shot lines)
box("CoverHallA", "Wall", V(4, 0, 26), V(12, 4, 28), C.Cover, smooth)
box("CoverHallB", "Wall", V(-34, 0, 40), V(-26, 4, 42), C.Cover, smooth)
box("CoverHallC", "Wall", V(16, 0, 70), V(24, 4, 72), C.Cover, smooth)
box("CoverHallD", "Wall", V(-30, 0, 78), V(-22, 4, 80), C.Cover, smooth)

-- Practice target spot: invisible marker, plus a cosmetic floor disc so the spot reads
local t = G.TargetPosition
box("PracticeTargetSpawn", "TargetSpawn", t - V(1, 0.1, 1), t + V(1, 0.1, 1), C.TargetMark, {
	Facing = V(0, 0, -1),
	Transparency = 1,
})
box("PracticeTargetDisc", "Cosmetic", t - V(3, 0, 3), t + V(3, 0.05, 3), C.TargetMark, smooth)

Arena.Parts = parts

-- Spawn and target placement notes for match:
-- Spawn pads: CFrame LookVector = Facing. Stand on top (pad top = pad.Position.Y + pad.Size.Y / 2).
-- PracticeTargetSpawn: CFrame.Position is on the floor surface; LookVector faces down the lane.

-- Fall recovery. A zone (XZ bounds, local) sends fallers to its point; otherwise the nearest point wins.
-- Points are local floor positions; ArenaService adds the standing root height.
export type RecoveryPoint = {
	Name: string,
	Position: Vector3,
	Facing: Vector3,
	ZoneMin: Vector2?, -- (x, z)
	ZoneMax: Vector2?,
}
Arena.RecoveryPoints = {
	{
		Name = "UpperRouteStart",
		Position = V((CW + H) / 2, G.LedgeHeight, G.LedgeStartZ + 2),
		Facing = V(0, 0, 1),
		ZoneMin = Vector2.new(CW - 2, G.LedgeEndZ - 2),
		ZoneMax = Vector2.new(H + 60, G.PitEndZ + 4),
	},
	{ Name = "LowRouteStart", Position = V(-27, 0, -62), Facing = V(0, 0, 1) },
	{ Name = "LanePocket", Position = V(0, 0, -20), Facing = V(0, 0, 1) },
	{ Name = "HallSouth", Position = V(-20, 0, 14), Facing = V(0, 0, 1) },
	{ Name = "Landing", Position = V(30, 0, 84), Facing = V(0, 0, -1) },
} :: { RecoveryPoint }

return Arena
