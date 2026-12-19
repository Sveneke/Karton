# Build 01 shared interfaces (lead-owned)

This is the contract every Build 01 system codes against. Change it only through the lead.
Source of truth for names: `src/shared/Tags.luau`, `src/shared/Types.luau`, `src/shared/Net.luau`,
`src/shared/Config/Controls.luau`, `src/shared/Config/Economy.luau`, `src/shared/Rules/*`.

Target playtest: first person, PC mouse and keyboard, solo Studio Play (F5) first, then 2 clients.

## Runtime layout

- Server: `src/server/init.server.luau` creates remotes, then `Shared.Loader` loads every ModuleScript in
  `src/server/Services`. Modules have optional `Priority` (lower first), `Init(registry)` (no yield) and
  `Start()` (own thread). Reach other services through `registry.Name`.
- Client: same with `src/client/Controllers`.
- Pure, Roblox-free logic lives in `src/shared/Rules` and is tested by `lune run tests/rules.spec.luau`.
- Everything visible (arena, rifle, arm, target) is built from Luau source at runtime. No asset IDs.

## Single owners

| Concern | Owner module |
| --- | --- |
| Input bindings | `client/Controllers/InputController` (lead). Listen to `ActionBegan/ActionEnded(action)`, `IsDown(action)`. Actions: Sprint, Slide, Jump, Grapple, Fire, Reload. Never bind keys elsewhere. |
| Camera updates (first person, FOV, roll) | `client/Controllers/CameraController` (presentation) |
| Spawning and respawn | `server/Services/MatchService` (match). `Players.CharacterAutoLoads = false`; match calls `LoadCharacter` and pivots to a spawn pad. |
| Payout | `server/Services/EconomyService` (match), using `Shared.Rules.RewardRules` |
| Arena geometry, fall recovery | `server/Services/ArenaService` (world) |
| Destructible parts | `server/Services/DestructionService` (world) |
| Movement physics | `client/Controllers/MovementController` (movement) |
| Grapple validation and kill evidence | `server/Services/MovementService` (movement) |
| Shots, damage, eliminations | `server/Services/WeaponService` (combat) |
| Local weapon handling | `client/Controllers/WeaponController` (combat) |
| Rifle and shoulder arm models | `shared/Equipment/*` builders (characters) |

## Tags and attributes (`Shared.Tags`)

Tags: `WallRun`, `GrappleAnchor`, `Destructible`, `Spawn`, `PracticeTargetSpawn`, `Cosmetic`, `PracticeTarget`.
Attributes: `LifeId` (every damageable Model), `GrapplePhase`, `GrapplePoint`, `MoveState`, `RecoveredAt`
(characters), `Health` (destructible parts), `SpawnGroup` (spawn pads).

Rules:
- Cosmetic parts: `CanCollide=false, CanQuery=false, CanTouch=false, Massless=true` plus the `Cosmetic` tag.
  Gameplay raycasts must ignore them.
- Grapple attaches only to `GrappleAnchor` parts (Build 01). The client picks the anchor closest to the
  reticle within range and a cone.
- Wallrun only on `WallRun` parts.

## Server-side module APIs

```lua
-- ArenaService (world)
ArenaService.GetSpawns(group: string?): { BasePart }          -- tagged Spawn pads
ArenaService.GetPracticeTargetSpawn(): BasePart?
ArenaService.FallY: number                                     -- below this, recovery
ArenaService.Recovered: Signal<Player>                          -- after a fall teleport
-- sets character attribute RecoveredAt = workspace:GetServerTimeNow() on recovery

-- DestructionService (world)
DestructionService.ApplyDamage(part: BasePart, amount: number, attacker: Player?) -> boolean -- true if it broke
DestructionService.ResetAll()                                  -- restore every destructible (round reset)
DestructionService.AnchorRemoved: Signal<BasePart>             -- a GrappleAnchor became unusable

-- MovementService (movement)
MovementService.GetKillEvidence(player: Player): Types.KillEvidence
MovementService.ClearCredit(player: Player, reason: string)    -- death, round reset, recovery
MovementService.IsAirborne(player: Player): boolean            -- server raycast under the root

-- WeaponService (combat)
WeaponService.Eliminated: Signal<Types.EliminationRecord>      -- exactly once per LifeId
WeaponService.Equip(player: Player, weaponId: string)          -- called by match on spawn; resets ammo
WeaponService.SetCombatEnabled(enabled: boolean)               -- match phases (and later the Sin pause)
WeaponService.RegisterTarget(model: Model, isPractice: boolean) -- non-player damageables (practice target)

-- MatchService (match)
-- Life ids: src/server/Lib/LifeIds.luau (lead). LifeIds.Assign(model) at every spawn, LifeIds.Get(model).
MatchService.RoundReset: Signal<number>                         -- round number, after cleanup
MatchService.Phase: Types.MatchPhase
```

## Remotes (`Shared.Net`)

See comments in `src/shared/Net.luau` for argument shapes. Highlights:
- `FireWeapon(weaponId, origin, direction, shotId)`: origin is the camera position, direction is the
  reticle ray. The server re-checks obstruction from the character's firing position.
- `GrappleState("Attach", anchor, point)` / `GrappleState("Release")`. Server validates attach (tag,
  range + tolerance, line of sight, alive) and sets `GrapplePhase` / `GrapplePoint` on the character.
- `RewardPopup(Types.RewardSummary)` to the killer, once per elimination.

## Kill credit rules (Build 01, temporary values in `Config/Economy`)

- One elimination per victim life: `EliminationLedger.Claim(lifeId)` guards it.
- Trickshot bonus = server-validated grapple release credited by `GrappleCredit` (attached at least
  `GrappleMinAttachTime`, within `GrappleReleaseWindow`, not landed, not dead) AND the server sees the
  shooter airborne at the kill.
- Decided (Sven, 2026-12-19): one release pays the bonus on every airborne kill inside the window, not once.
- Headshot bonus is separate and stacks.
- Practice kills pay practice money and never change competitive scores.

## Client-side module APIs

```lua
-- MovementController (movement)
MovementController.State: Types.MoveState
MovementController.StateChanged: Signal<(new: Types.MoveState, old: Types.MoveState)>
MovementController.Grapple: { Phase: Types.GrapplePhase, Point: Vector3?, Anchor: BasePart?,
                              CooldownEndsAt: number, ReleasedAt: number? }   -- os.clock() times
MovementController.GrappleChanged: Signal<Types.GrapplePhase>
MovementController.GetGrappleTarget(): (BasePart?, Vector3?)  -- what Q would hit right now (HUD)
MovementController.GetSpeed(): number

-- WeaponController (combat)
WeaponController.Ammo: number
WeaponController.MagazineSize: number
WeaponController.Reloading: boolean
WeaponController.Fired: Signal<()>                -- each local shot (viewmodel kick, camera kick)
WeaponController.AmmoChanged: Signal<()>

-- ViewmodelController (characters)
ViewmodelController.GetMuzzleWorldPosition(): Vector3?

-- CameraController (presentation)
CameraController.GetAimRay(): Ray                  -- center reticle ray; weapons aim with this
```

Death, respawn and round change: every client controller resets its per-character state on
`Humanoid.Died` / `CharacterAdded`, and must not create a second connection to input signals.

## Additions agreed during integration

- `WeaponController.WeaponId`, `WeaponController.HitConfirmed`; `WeaponService.CanDamage`, `ResetLedger`,
  `IsCombatEnabled`, `GetState`. `WeaponState` also carries `LastShotId`, `ReloadRemaining`, `CombatEnabled`.
- `CameraController.GetCameraCFrame()` (includes this frame's kick and roll).
- `MatchHudController.StateChanged` / `GetState()`: the only client listener of `MatchState`; other HUD reads it.
- `EconomyService.Awarded` signal (MatchService scores from it). `EliminationFeed` carries `Practice`.
- `TeamService.Relationship(viewer, other) -> "Self" | "Friendly" | "Opponent"`.
- `ArenaService.GetRecoveryCFrame`, `DestructionService.IsBroken`, `ViewmodelController.IsActive`.
- Render order: movement Input+1, camera pre Camera-1 / post Camera+1, weapon Camera+1, viewmodel Camera+2,
  HUD Camera+3.
- `InputController` lets Jump and Sprint through even when Roblox marked them processed (default controls and
  shift-lock bind those keys); `EnableMouseLockOption` is off in `default.project.json`.
