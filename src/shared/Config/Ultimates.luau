--!strict
local Types = require(script.Parent.Parent.Types)

-- Seven Cardinal Sins: selectable ultimates with a shared countdown.
-- Names are set; effects, durations and the countdown length are placeholders awaiting design decisions.
local Ultimates = {
	SharedCountdown = 90, -- seconds until every player's ultimate is ready

	Sins = {
		Pride = { Id = "Pride", Sin = "Pride", DisplayName = "Pride", Description = "TBD", Duration = 10 },
		Greed = { Id = "Greed", Sin = "Greed", DisplayName = "Greed", Description = "TBD", Duration = 10 },
		Lust = { Id = "Lust", Sin = "Lust", DisplayName = "Lust", Description = "TBD", Duration = 10 },
		Envy = { Id = "Envy", Sin = "Envy", DisplayName = "Envy", Description = "TBD", Duration = 10 },
		Gluttony = {
			Id = "Gluttony",
			Sin = "Gluttony",
			DisplayName = "Gluttony",
			Description = "TBD",
			Duration = 10,
		},
		Wrath = { Id = "Wrath", Sin = "Wrath", DisplayName = "Wrath", Description = "TBD", Duration = 10 },
		Sloth = { Id = "Sloth", Sin = "Sloth", DisplayName = "Sloth", Description = "TBD", Duration = 10 },
	} :: { [string]: Types.UltimateDef },
}

return Ultimates
