# Known issues

- Build 01 has not been playtested. Every gameplay feature is untested in-game until confirmed.
- No lag compensation: against moving players, a shot that looks like a hit can be rejected. The practice target is static.
- At grapple speed with real network latency, the server's shot-origin tolerance (6 + 0.1 x speed studs) may reject shots. Studio local play should be fine.
- Wallrunning with the wall on your RIGHT: the server's head-to-muzzle check can hit the wall and eat the shot. The practice route keeps the wall on the left.
- While sliding under the low beam, the camera may clip into it (camera ~3.1 studs up, beam at 3.0).
- R15 is assumed. On R6 avatars the slide does not lower the body.
- The third-person rifle is carried at the hip with no arm pose (lanky rig and animations are Build 02).
- A single grapple release can pay the bonus on more than one kill while you stay airborne inside the 3 s window. Open design question.
- The mouse cursor is hidden for the whole session (future menus need to turn it back on).
- Movement registers collision group "KartonLowStance" for sliding; may move to a central place later.
- Character tint colors the default Roblox body parts only; accessories and clothing keep their colors.
- If Rojo's Connect fails with a place ID error: `default.project.json` only allows syncing into place
  `136107022757009`. Make sure you opened that place, not a local file. To try the build without the live place,
  open `build/Karton-01.rbxlx` instead.
