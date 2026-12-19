# Features

Status of what exists in code. "Untested in-game" means it builds, passes lint/format and unit tests, and was
reviewed, but nobody has played it in Studio yet. Nothing is marked as working until it has been playtested.

## Build 01: The first grapple kill

Solo playtest by Sven on 2026-12-19: the rifle, kills and the grapple-release bonus work. Feel issues are logged
in TODO.md under Build 02 input. Rows below still say "untested" where nothing specific was confirmed; multiplayer
is untested.

| Feature | Where | Status |
| --- | --- | --- |
| Practice arena (low slide route, wallrun wall, grapple anchor over a pit, firing lane, breakable panel, spawns A/B), built from code at y=200 | `ArenaService`, `Config/Arena` | Untested in-game. Sightlines and reachability checked numerically. |
| Fall recovery (teleport back to the ledge, no death) | `ArenaService` | Untested in-game |
| Breakable shortcut panel, bounded debris, auto-restore in practice, reset each round | `DestructionService` | Untested in-game |
| Single input owner with rebindable defaults (WASD, Shift, C, Space, Q/RMB, LMB, R) | `InputController`, `Config/Controls` | Untested in-game |
| Sprint, slide (stays low under beams), jump, wallrun, wall jump | `MovementController`, `Config/Movement` | Untested in-game |
| Shoulder grapple: anchor pick near reticle, steerable pull, release arc, 0.8 s release cooldown | `MovementController` | Untested in-game |
| Server grapple validation and release credit (landing, death, recovery, expiry clear it) | `MovementService`, `Rules/GrappleCredit` | Unit-tested rules, untested in-game |
| Original low-poly automatic rifle: 24 mag, reload, headshots, tracers | `WeaponController`, `WeaponService`, `Equipment/RifleModel` | Works solo (Sven) |
| Server hit validation (cadence, ammo, origin, range, cover from the real firing position), one elimination per life | `WeaponService`, `Rules/EliminationLedger` | Unit-tested ledger, untested in-game |
| First-person viewmodel (rifle low right, claw upper left, cable), third-person back arm and cable for others | `ViewmodelController`, `ShoulderArmController`, `EquipmentService` | Untested in-game |
| First-person camera, speed FOV, wallrun roll, shot kick | `CameraController` | Untested in-game |
| HUD: reticle, ammo, grapple readiness, hit markers, score, cash, itemized reward card, "SPECIAL DELIVERY" | `HudController`, `MatchHudController` | Untested in-game |
| Solo Practice with orange target, auto switch to Free For All at 2+ players, quick respawn, fast round reset | `MatchService`, `PracticeTargetService`, `GameModeService` | Unit-tested round rules, untested in-game |
| Itemized payout, practice money separate from competitive | `EconomyService`, `Rules/RewardRules` | Grapple bonus confirmed solo by Sven |

## Build 02: Make movement feel like Karton (all untested in-game)

| Feature | Where | Status |
| --- | --- | --- |
| Gravity 140 (set once by the server), same jump and wall-jump heights, 75 studs/s terminal fall | `Config/Movement`, `MovementService`, `MovementController` | Offline sim at 10-60 FPS, untested in-game |
| 0.6 s reduced-gravity float after a real grapple release (pull >= 0.2 s) | `MovementController` | Offline sim, untested in-game |
| Jump buffer and coyote time, low-FPS-safe slide buffer, grapple arrival without overshoot | `MovementController` | Offline sim, untested in-game |
| Studio-only overlay (F3), simulated frame cap (F4), run log (F6) | `MovementDebugController` | Untested in-game |
| Thin, tall body for everyone (uniform look) | `Config/CharacterLook`, `MatchService` | Untested in-game |
| Procedural poses for every character: sprint, slide, air, wallrun, grapple reach, landing, aim, recoil, reload | `CharacterPoseController` | Mock-tested math, untested in-game |
| Third-person rifle held in both hands; reload replicated to others | `EquipmentService`, `WeaponService` | Untested in-game |
| Camera ceiling guard under the slide beam, landing dip, adjustable roll, frame-rate independent sway | `CameraController`, `ViewmodelController` | Untested in-game |
| Placeholder sounds (stock client sounds; shot is silent until an authorized sound exists) | `AudioController` | Untested in-game |
| Animated itemized reward card | `HudController` | Untested in-game |

## From the skeleton

| Feature | Status |
| --- | --- |
| Rojo project + Studio live sync | Confirmed by Sven on 2026-12-19 (skeleton loads in Studio). |
| Service/Controller loader, remotes (`Net`) | Confirmed loading in Studio with the skeleton. |
| Relative team tint (blue friends / orange enemies) | Implemented for default avatars. Untested in-game. |
| Random mid-match events | Announced ~every 60s during a round; no effects yet. |
| Ultimate selection (server side) | Accepts a sin choice; no UI, countdown or effects. |
