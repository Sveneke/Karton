--!strict
--[[
	RifleModel (owner: karton-characters)

	Original low-poly automatic rifle ("Karton boxer"), built entirely from parts. No asset IDs.
	Silhouette: chunky boxy receiver with a raised top hump, forward-raked magazine, short stubby
	cylindrical barrel shroud with a bright yellow accent ring, skeleton stock and a backswept grip.

	Build(scale?) -> Model
	  - PrimaryPart "Grip" (the pistol grip).
	  - Attachment "Muzzle" (barrel tip, LookVector = firing direction) and Attachment "Grip"
	    (right-hand hold point, oriented with the rifle: -Z forward, +Y up) on the Grip part.
	  - Attachment "Support" (left-hand hold under the handguard) and Attachment "MagWell" (where the
	    left hand grabs the magazine while reloading), also on the Grip part. Used by
	    client/Controllers/CharacterPoseController for the third-person arm IK.
	  - Every part unanchored, welded to Grip with WeldConstraints, and Cosmetic: Massless,
	    CanCollide/CanQuery/CanTouch false, CastShadow false, tagged Tags.Cosmetic.

	Rifle frame: origin = hand hold point, -Z = barrel direction, +Y = up. Full scale is about
	3.1 studs long; third person uses ~0.7, the viewmodel ~0.45 (callers pick, TEMP values).
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local TagsModule = require(Shared.Tags)
local WeaponTuning = require(Shared.Config.WeaponTuning)

local Tags = TagsModule.Tags

local RifleModel = {
	SupportAttachmentName = "Support",
	MagWellAttachmentName = "MagWell",
}

-- Palette (team-neutral so team tint never reads on the weapon). TEMP look values.
RifleModel.Colors = {
	Body = Color3.fromRGB(46, 48, 54),
	BodyLight = Color3.fromRGB(78, 82, 92),
	Accent = Color3.fromRGB(255, 214, 40),
	Lens = Color3.fromRGB(120, 255, 170),
}

local function cosmetic(part: BasePart)
	part.Anchored = false
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.CastShadow = false
	part.Locked = true
	CollectionService:AddTag(part, Tags.Cosmetic)
end

function RifleModel.Build(scale: number?): Model
	local s = scale or 1
	local C = RifleModel.Colors
	local model = Instance.new("Model")
	model.Name = "KartonRifle"
	model:SetAttribute("KartonScale", s)

	local function part(
		name: string,
		size: Vector3,
		cf: CFrame,
		color: Color3,
		material: Enum.Material?,
		shape: Enum.PartType?
	): Part
		local p = Instance.new("Part")
		p.Name = name
		p.Shape = shape or Enum.PartType.Block
		p.Size = size * s
		p.CFrame = cf.Rotation + cf.Position * s
		p.Color = color
		p.Material = material or Enum.Material.SmoothPlastic
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		cosmetic(p)
		p.Parent = model
		return p
	end

	local V = Vector3.new
	local rad = math.rad
	-- Cylinders run along their X axis; this turns them to run along Z (the barrel).
	local alongZ = CFrame.Angles(0, rad(90), 0)

	-- Pistol grip, swept back 15 degrees. PrimaryPart.
	local grip =
		part("Grip", V(0.26, 0.62, 0.34), CFrame.new(0, -0.12, 0.1) * CFrame.Angles(rad(-15), 0, 0), C.Body)
	model.PrimaryPart = grip

	-- Chunky receiver with a raised hump and a small optic.
	part("Receiver", V(0.44, 0.56, 1.3), CFrame.new(0, 0.45, -0.25), C.Body)
	part("ReceiverHump", V(0.32, 0.16, 0.95), CFrame.new(0, 0.8, -0.18), C.BodyLight)
	part("Optic", V(0.22, 0.22, 0.34), CFrame.new(0, 0.97, -0.1), C.Body)
	part("OpticLens", V(0.16, 0.14, 0.04), CFrame.new(0, 0.97, -0.28), C.Lens, Enum.Material.Neon)
	part("SideStripe", V(0.46, 0.08, 1.0), CFrame.new(0, 0.58, -0.25), C.Accent, Enum.Material.Neon)

	-- Handguard and the short, fat barrel shroud with an accent ring.
	part("Handguard", V(0.38, 0.32, 0.5), CFrame.new(0, 0.36, -0.86), C.BodyLight)
	part("Shroud", V(0.6, 0.4, 0.4), alongZ + V(0, 0.5, -1.2), C.Body, nil, Enum.PartType.Cylinder)
	part(
		"ShroudRing",
		V(0.09, 0.44, 0.44),
		alongZ + V(0, 0.5, -1.0),
		C.Accent,
		Enum.Material.Neon,
		Enum.PartType.Cylinder
	)
	part("Barrel", V(0.36, 0.14, 0.14), alongZ + V(0, 0.5, -1.66), C.BodyLight, nil, Enum.PartType.Cylinder)
	part("MuzzleBrake", V(0.24, 0.24, 0.14), CFrame.new(0, 0.5, -1.86), C.Body)

	-- Forward-raked box magazine.
	part(
		"Magazine",
		V(0.26, 0.78, 0.38),
		CFrame.new(0, -0.02, -0.62) * CFrame.Angles(rad(20), 0, 0),
		C.BodyLight
	)
	part(
		"MagazineBase",
		V(0.3, 0.08, 0.42),
		CFrame.new(0, -0.38, -0.76) * CFrame.Angles(rad(20), 0, 0),
		C.Accent
	)

	-- Trigger guard.
	part("TriggerGuard", V(0.08, 0.08, 0.36), CFrame.new(0, 0.1, -0.18), C.Body)

	-- Skeleton stock: top bar, slanted lower bar and a tall butt plate.
	part("StockTop", V(0.28, 0.2, 0.8), CFrame.new(0, 0.55, 0.75), C.Body)
	part("StockLower", V(0.2, 0.14, 0.7), CFrame.new(0, 0.18, 0.82) * CFrame.Angles(rad(-18), 0, 0), C.Body)
	part("ButtPlate", V(0.32, 0.72, 0.16), CFrame.new(0, 0.32, 1.18), C.BodyLight)
	part("ButtPad", V(0.34, 0.2, 0.18), CFrame.new(0, 0.56, 1.19), C.Accent)

	-- Attachments: hand hold point (rifle frame origin) and barrel tip.
	local gripAtt = Instance.new("Attachment")
	gripAtt.Name = WeaponTuning.GripAttachmentName
	gripAtt.CFrame = grip.CFrame:ToObjectSpace(CFrame.identity)
	gripAtt.Parent = grip

	local muzzleAtt = Instance.new("Attachment")
	muzzleAtt.Name = WeaponTuning.MuzzleAttachmentName
	muzzleAtt.CFrame = grip.CFrame:ToObjectSpace(CFrame.new(0, 0.5 * s, -1.95 * s))
	muzzleAtt.Parent = grip

	local supportAtt = Instance.new("Attachment")
	supportAtt.Name = RifleModel.SupportAttachmentName
	supportAtt.CFrame = grip.CFrame:ToObjectSpace(CFrame.new(0, 0.18 * s, -0.75 * s))
	supportAtt.Parent = grip

	local magAtt = Instance.new("Attachment")
	magAtt.Name = RifleModel.MagWellAttachmentName
	magAtt.CFrame = grip.CFrame:ToObjectSpace(CFrame.new(0, -0.2 * s, -0.7 * s))
	magAtt.Parent = grip

	for _, child in model:GetChildren() do
		if child:IsA("BasePart") and child ~= grip then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = grip
			weld.Part1 = child
			weld.Parent = child
		end
	end

	return model
end

return RifleModel
