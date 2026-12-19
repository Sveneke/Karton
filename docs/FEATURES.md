# Features

Status of what exists in code. "Untested in-game" means it has been linted/built but nobody has played it in
Studio yet. Nothing is marked as working until it has been playtested.

| Feature | Status |
| --- | --- |
| Rojo project + Studio live sync | Builds with `rojo build`. Untested in Studio. |
| Service/Controller loader | Implemented. Untested in-game. |
| Remote declarations (`Net`) | Implemented. Untested in-game. |
| Match loop (Intermission → Starting → InProgress → Ending) | Skeleton: phases + timers broadcast. Untested in-game. |
| Game mode rotation (TDM ↔ FFA) | Skeleton: team assignment, time limit only. Untested in-game. |
| Placeholder HUD (phase + countdown) | Implemented. Untested in-game. |
| Relative team tint (blue friends / orange enemies) | Implemented for default avatars. Untested in-game. |
| Sprint (hold Left Shift) | Implemented. Untested in-game. |
| Random mid-match events | Picks and announces an event ~every 60s during a match; no effects yet. Untested in-game. |
| Ultimate selection (server side) | Accepts a sin choice; no UI, countdown or effects. Untested in-game. |
| In-memory money | Stub only, nothing awards money yet. |
| Weapons | Config pipeline + two placeholder weapons; no firing yet. |
| Destructible environment | Stub only (counts parts tagged `Destructible`). |
