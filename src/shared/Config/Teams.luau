--!strict
-- Team identity. Friendlies are always light blue and opponents bright orange,
-- from each player's own point of view (also in Free For All, where everyone else is "Opponent").

local Teams = {
	Friendly = {
		Name = "Friendly",
		Color = Color3.fromRGB(110, 200, 255), -- light blue
		BrickColor = BrickColor.new("Pastel Blue"),
	},
	Opponent = {
		Name = "Opponent",
		Color = Color3.fromRGB(255, 120, 20), -- bright orange
		BrickColor = BrickColor.new("Deep orange"),
	},
}

return Teams
