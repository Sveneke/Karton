# Known issues

- Build 02 has not been playtested. Everything new in Build 02 is untested in-game until confirmed.
- No lag compensation: against moving players, a shot that looks like a hit can be rejected. The practice target is static.
- At grapple speed with real network latency, the server's shot-origin tolerance (6 + 0.1 x speed studs) may reject shots. Studio local play should be fine.
- Wallrunning with the wall on your RIGHT: the server's head-to-muzzle check can hit the wall and eat the shot. The practice route keeps the wall on the left.
- Build 02 lowers the camera under the slide beam. Not yet confirmed in Studio. The server still fires from the Head, so a shot just before the beam might hit the beam face (needs a Studio check).
- R15 is assumed. On R6 avatars the slide does not lower the body.
- The mouse cursor is hidden for the whole session (future menus need to turn it back on).
- Movement registers collision group "KartonLowStance" for sliding; may move to a central place later.
- Character tint colors the default Roblox body parts only; accessories and clothing keep their colors.
- If Rojo's Connect fails with a place ID error: `default.project.json` only allows syncing into place
  `136107022757009`. Make sure you opened that place, not a local file. To try the build without the live place,
  open `build/Karton-01.rbxlx` instead.
- Third-person poses are client-side and hit tests use unposed server parts; poses are limited so the Head moves at most 0.5 studs and the torso 0.75 studs.
- The third-person rifle stock sinks into the right chest a little; while grappling the left hand leaves the rifle.
- F4's simulated frame cap busy-waits the client; Roblox may throttle physics differently than on a genuinely slow PC.
- Shot sound is silent (no authorized gunshot sound yet). Other sounds are re-pitched stock character sounds.
- Movement overhaul (Build 02 repair): air control is deliberately low (Movement.Momentum.AirAccel), and there is no ground snap, so bumps at high speed can launch you. Both TEMP, tune after playtest.
- On Sven's Studio the PlayerModule controls are not found; movement then reads WASD/arrow keys directly. Gamepad and mobile input need the controls (later).
- A slide that starts less than about 3 studs before the low beam can clip it while the stance drops.
