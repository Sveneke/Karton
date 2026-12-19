--!strict
local Types = require(script.Parent.Parent.Types)

-- Random mid-match events, rolled roughly every `Interval` seconds.
-- The events below are placeholder ideas only: which events ship is a creative decision.
local MatchEvents = {
	Interval = 60,
	IntervalJitter = 10, -- +/- seconds so events don't feel clockwork

	Events = {
		{ Id = "LowGravity", DisplayName = "Low Gravity", Duration = 20, Weight = 1 },
		{ Id = "DoubleMoney", DisplayName = "Double Money", Duration = 20, Weight = 1 },
		{ Id = "SpeedRush", DisplayName = "Speed Rush", Duration = 20, Weight = 1 },
	} :: { Types.MatchEventDef },
}

return MatchEvents
