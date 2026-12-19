--!strict
--[[
	CharacterLook (owner: karton-characters, wired by the lead into MatchService spawning)

	The lanky, thin Karton silhouette. MatchService loads every character with the HumanoidDescription
	built here (Player:LoadCharacterWithHumanoidDescription), so the real collision and hit parts are
	scaled. Nothing cosmetic changes the hit area.

	EVERY VALUE IS TEMP (Build 02). Not a design decision.
	UseAvatarLook = false gives everyone the same plain body so team tint reads clearly. Sven decided
	(2026-12-19): same Karton body for everyone for now; player customization comes later.

	Movement depends on the resulting height: Config/Movement Slide.StandClearance and the arena's low
	beam (3.0 studs) assume a character no taller than about 5.6 studs standing.
]]

local CharacterLook = {
	UseAvatarLook = false, -- Sven's decision for now: uniform Karton body (customization later)
	Scales = {
		-- Estimated standing height with these values: about 5.3-5.5 studs (R15 blocky base ~5.2 at
		-- scale 1; BodyType adds a few percent). Must stay <= ~5.6 (Slide, 3.0-stud low beam).
		-- In Studio, CharacterPoseController prints the measured height of your character on spawn.
		Height = 1.02, -- TEMP (was 1.05: kept under the 5.6 cap); the lanky read comes from Width/Depth
		Width = 0.75, -- TEMP thin (torso ~1.5 studs wide instead of 2); thinner shrinks the hit area
		Depth = 0.75, -- TEMP thin
		Head = 0.9, -- TEMP small head makes the body read longer; below ~0.85 headshots get unfair
		Proportion = 1, -- TEMP 0 = normal, 1 = slender (longer limbs, narrower torso)
		BodyType = 0.3, -- TEMP 0 = classic blocky, 1 = more human proportions (also adds height)
	},
}

-- Returns the description to load. `base` is the player's own description when UseAvatarLook is on.
function CharacterLook.Describe(base: HumanoidDescription?): HumanoidDescription
	local desc = if CharacterLook.UseAvatarLook and base
		then base:Clone()
		else Instance.new("HumanoidDescription")
	local s = CharacterLook.Scales
	desc.HeightScale = s.Height
	desc.WidthScale = s.Width
	desc.DepthScale = s.Depth
	desc.HeadScale = s.Head
	desc.ProportionScale = s.Proportion
	desc.BodyTypeScale = s.BodyType
	return desc
end

return CharacterLook
