# Build 02 shared interfaces (lead-owned)

Extends `BUILD01_INTERFACES.md`. Change only through the lead. Every number is TEMP.

## Input (lead)

`Config/Controls`: new Studio-only actions `DebugOverlay` (F3), `DebugFrameCap` (F4), `DebugRunReset` (F6).
Only `MovementDebugController` listens to them, and it ignores them unless `RunService:IsStudio()`.

## Character look (characters, wired by lead)

`Config/CharacterLook`: `Describe(base?) -> HumanoidDescription` with TEMP scales (thin and tall).
`MatchService.spawnNow` loads every character with `Player:LoadCharacterWithHumanoidDescription`.
The real R15 parts are scaled, so the server hit area matches what players see.

## Gravity and fall feel (movement)

- `Config/Movement.Gravity` (TEMP). `MovementService` sets `Workspace.Gravity` once at Start. Nothing else
  writes `Workspace.Gravity` (a later Low Gravity event goes through MovementService).
- Jump and wall-jump heights stay as in Build 01 (arena reachability); speeds are derived from gravity.
- Terminal fall speed and a short reduced-gravity window after a grapple release (TEMP values in
  `Config/Movement`). Both behave the same at 10 and 60 FPS.

## MovementController additions (movement)

```lua
MovementController.Landed: Signal<number>          -- fires once per landing, arg = downward speed (studs/s, >= 0)
MovementController.GetVerticalSpeed(): number      -- root Y velocity (studs/s)
MovementController.GetDebugInfo(): {
  State: Types.MoveState, Speed: number, VerticalSpeed: number,
  GrapplePhase: Types.GrapplePhase,
  SinceRelease: number?,          -- seconds since the last attached pull ended (nil if never)
  CooldownLeft: number,           -- seconds until the grapple can fire again (0 = ready)
  LastEndReason: Types.GrappleEndReason?,
  FloatLeft: number,              -- seconds left of the post-release reduced gravity (0 = none)
  Gravity: number,                -- Workspace.Gravity
}
```

## MovementDebugController (movement, new, Studio only)

F3 overlay: FPS and frame time, state, horizontal and vertical speed, grapple phase, time since release,
cooldown, float left, gravity. Run log of the last runs on the same route (time, top speed, airtime, max fall
speed, how it ended). F4 cycles a simulated frame cap (off/30/15/10 FPS) by busy-waiting in a render step,
F6 clears the log. Never active outside Studio.

## CharacterPoseController (characters, new, client, every character)

Procedural poses layered on the default Animate script by writing `Motor6D.Transform` in
`RunService.PreSimulation` (after animators). Inputs: replicated `MoveState`, `GrapplePhase`, `GrapplePoint`
attributes, and `ShotReplicate` for other players firing (local player: `WeaponController.Fired` /
`Reloading`). Hit fairness: poses must keep the Head within 0.5 studs and the torso within 0.75 studs of their
unposed positions (the server raycasts against unposed server parts).

## Presentation (presentation)

`CameraController.Tuning.WallrunRollDeg` stays the roll knob; also `CameraController.SetRollScale(0..1)` for a
future settings menu. Landing feedback reads `MovementController.Landed` (guard if missing).
Sounds: only built-in `rbxasset://sounds/...` paths that ship with the client, or silence. No asset ids.

## Additions agreed during integration

- `MovementService.SetGravity(g?)`: the only writer of `Workspace.Gravity`; nil restores `Movement.Gravity`.
- `Attributes.Reloading` (`KartonReloading`, boolean on characters), written by `WeaponService.sendState`.
- `WeaponTuning.ServerMuzzleOffset` = (0.3, 0.55, 1.75), matching the shouldered rifle on `KartonRifleMotor`
  (UpperTorso -> Grip). `RifleModel` adds `Support` and `MagWell` attachments.
- `AudioController.Play(name, speed?, volume?)`, `SetVolume(0..1)`; `CameraController.GetRollScale()`.
- MovementService MoveState throttle defers (never drops) the newest report.
- Movement overhaul: `GetDebugInfo()` also returns `Grounded`, `RawGrounded`, `GroundGap`, `TargetSpeed`, `MoverActive`,
  `Bumped`. Pure movement math lives in `Shared.Rules.MovementMath` (tests/movement.spec.luau). The ground check and a
  planar LinearVelocity mover replace Humanoid FloorMaterial/WalkSpeed for gameplay speed.
