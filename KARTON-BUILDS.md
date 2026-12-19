# Karton | Coding prompts

Sven is the solo developer and game director. The main Claude Code session leads. The confirmed first playtest is FIRST PERSON, PC MOUSE AND KEYBOARD. Keep the rifle and the deploying robotic grapple visible together. The game should make it satisfying to turn speed into an accurate kill, then funny to see how you earned it.

## Working rules for each build

- Read CLAUDE.md, inspect the current project and build on existing work. A prompt to implement a build means edit real files, connect the features and test what you can. Skip completed work after checking it. Preserve unrelated edits.
- The lead owns startup, shared interfaces, network messages, configuration boundaries and integration. Before delegation, define the minimum shared data needed. Assign each specialist a goal, writable paths and a pass condition. Use up to three independent writers at once, with one writer per file. If a specialist is unavailable, complete their work in the lead session.
- Keep gameplay responsive locally. The server validates player requests and decides damage, eliminations, rewards, match state and ability activation. Separate cosmetic visuals from gameplay collisions and hit tests. Keep temporary settings easy to tune. No final balancing decisions yet.
- Use karton-qa for a read-only review of the integrated diff and expected behavior. The lead runs available tests, fixes reproducible blockers, rebuilds and reports remaining risks. Never confuse a file review, a successful build, a solo Studio run and a multi-client Studio test.
- Use original geometry and authorized assets. Never invent asset IDs. No public release, asset uploads, spending, global setup changes or destructive resets.
- Finish with a short handoff. Give me the exact file or connection to open, controls, what you verified, what still needs Studio, and a short test with expected results. Report blockers precisely. Stop at this build's playtest.

## Build 01 | The first grapple kill

Start coding. I want to spawn holding a rifle, sprint into a slide, jump onto a wall, grapple across a gap, let go, and shoot a target before landing. The shot should feel earned. I should immediately see why it paid extra, then be able to retry.

### Lead starts here

Inspect the actual project and available Studio, Rojo and test tools. Preserve the existing workflow. If the project has no game code, create a small runnable Luau project with client, server and shared code, a mapped place and working entry points. Keep the arena and placeholder equipment reproducible from source. No lobby, asset downloads or second human required.

First get a spawn, camera and visible floor working. Agree on the movement state and release time, surface tags, shot request, unique elimination per victim life, and confirmed reward summary. Keep those interfaces small. Use one owner each for input bindings, camera updates, spawning and payout. Bind once and clean up on death, reset or round change.

### First three assignments

1. karton-world builds a compact practice arena. A low route lets me slide through cover. An upper route gives me a long wall, a visible overhead grapple point across a gap and a clear shot back into the same lane. Make it possible to connect the moves in one continuous run. Include safe spawns, a fast recovery after a fall, and one panel that breaks to open a shortcut and resets next round. Check reachability against the actual movement settings.
2. karton-movement builds sprint, a functional slide with safe standing clearance, jump, wallrun, wall jump and grapple. Preserve momentum across transitions. Let me steer the pull, release into an arc and keep aiming. End the pull on release, timeout, lost anchor or death. Give release a short cooldown so I cannot stay airborne by tapping. Expose deployment and valid release information to visuals and scoring. Ignore inputs consumed by chat or menus.
3. karton-combat builds one original, low-poly automatic rifle with a fast kill from a few accurate hits, reload, magazine, head hits and clear feedback. The center reticle sets aim. Resolve obstruction at the actual firing position so hidden muzzles cannot shoot through cover. Validate shooter state, ammo, cadence, range, direction, line of sight and target on the server. Handle a practice target and hostile players through the same hit and elimination logic. Emit one elimination per victim life. Leave cash to karton-match.

### Integrate these three assignments next

1. karton-characters builds a simple articulated shoulder rig and rifle model. The arm folds against the back, swings over the shoulder, fires a visible tether and retracts. In first person, show the rifle low on one side and the claw entering from the opposite upper edge. Keep both out of the center. Other players see the real back-mounted arm and cable. Use procedural poses if animation assets are absent. Hide duplicate local geometry and keep cosmetics out of raycasts.
2. karton-match makes solo Studio play instant. Spawn a bright orange practice target facing the shot lane. Have it respawn and show practice money separately. When a second player joins, transition cleanly to Free For All with protected spawn locations, quick respawns and a fast round reset. Keep money in memory for now. Give exactly one itemized award per elimination. Use validated recent grapple release plus airborne state for a trickshot bonus, with a separate stackable headshot bonus. A landing, death or expired window clears release credit. Reject duplicate claims. Practice never affects competitive scores.
3. karton-presentation builds the first-person camera and compact HUD. Show a centered reticle, ammo, grapple readiness, confirmed hit marker, score and reward math. Keep the aim point stable while the rifle and arm move. Make a clean grapple-release elimination flash “SPECIAL DELIVERY” beside the payout. This is a working joke, easy to replace. Support normal and ultrawide displays. Keep the next-round transition brief.

### Test bindings

Use these as rebindable first-pass defaults unless Sven has already specified an alternative. WASD moves, hold Left Shift to sprint, C slides, Space jumps or kicks off a wall, and moving alongside a valid wall while airborne starts a wallrun. Hold Q to grapple, release Q to detach. Also allow right mouse as an alternate grapple input in this test so both strafe keys stay free. Left mouse fires even during traversal. R reloads. Route alternate inputs through the same action and cooldown. Keep balance values provisional.

### Deliver and prove it

Use the project's existing build workflow. For a fresh Rojo project with the CLI available, create the output directory and run `rojo build -o build/Karton-01.rbxlx` from the mapped project root. Confirm the file exists and the expected scripts are present. If a tool is missing, finish the source and mapping, then give the shortest accurate Windows steps for opening it in Studio. Keep any existing Studio place safe.

Run available checks. Include small deterministic tests for duplicate elimination, grounded versus airborne payout, expired grapple credit and round reset. If you can control Studio, perform these tests too. Otherwise list them as pending.

- Solo, Test / F5. Spawn armed with no waiting screen. Get a normal kill. Repeat via wallrun and grapple, release and finish the target before landing. Use body shots for both runs to isolate the grapple bonus. The second kill shows the bonus exactly once. Repeat after landing and confirm no stale bonus. Test both routes, reload and a fall.
- Studio, Server & Clients / two clients. Confirm the opponent sees the shoulder arm, a wall blocks damage and each kill produces one payout. Reset during a pull, respawn, then shoot and grapple again. Finish a round. Verify no stuck camera, duplicate inputs, stranded cable or broken panel in the next round.

Return the handoff and stop before Build 02.

## Build 02 | Make movement feel like Karton

Implement this pass using my playtest notes and the working Build 01. Reproduce the reported issues first. Keep a baseline before changing movement numbers. Prioritize input delay, abrupt speed loss, camera clipping and shots that miss the reticle.

Have karton-movement add a Studio-only toggle showing speed, movement state, release time and cooldown. Use the same route to compare successive runs. Have karton-characters build the lanky, thin silhouette and blend locomotion, slide, jump, wallrun, grapple and landing with firing and reloading. Keep the rig aligned to a fair, readable hit area. Have karton-presentation refine feedback with subtle kick, clear sounds where available and a legible reward animation. Keep the reticle steady and camera roll adjustable.

Pass when a player can chain the route from either side, fire through every transition, and see an opponent perform the same sequence without the weapon, arm or camera getting stuck. Check at different frame rates when possible. Keep any measurements tied to actual runs.

## Build 03 | Back-to-back matches

Implement TDM alongside FFA. Let karton-match own mode selection, team assignments, late joins, team scores, transitions and per-round cleanup. Use a simple rotation for testing unless Sven has chosen a voting system. Keep solo practice available. Have karton-world tune spawn cover and alternate routes. Have karton-characters and karton-presentation show light blue allies, bright orange opponents and a non-color ally marker from each viewer's perspective. In FFA every other player is hostile. Keep the friendly-fire rule configurable and tell me the test default.

Pass when a player can join mid-round, leave and rejoin, play FFA into TDM and return to FFA without a long lobby, stale team colors, leftover scores or duplicated payout. Check with three clients for the ally and opponent views, or explicitly mark that view test pending.

## Build 04 | Chaos that changes the route

Build a reversible event system and extend destruction. karton-match schedules an event roughly every minute of active play. karton-world makes designated cover and shortcuts change on the server and reset. karton-presentation gives a short, funny warning with a clear end cue. Use double money and a temporary opening of a high route as provisional examples. Keep debris bounded, preserve an escape route, detach invalid grapples and show late joiners the correct arena state.

Pass when double money applies once on an eligible kill, expires cleanly, and the next round starts with intact geometry and standard rewards. Include an accelerated Studio test so I can check several events quickly.

## Build 05 | Weapon packs and trickshots

Give karton-combat one playable example each for explosives, magic and sci-fi alongside the rifle. Use distinct test behavior for each pack. Let karton-characters make original, readable low-poly shapes and matching first-person poses. Have karton-match and karton-presentation extend the existing itemized trickshot system to cover the new weapons. Decide and label a temporary rule for scoring delayed hits, then test it consistently. Keep test loadout switching available in Studio without adding a shop.

Pass when each weapon works during wallrun and grapple, one victim earns one payout even with overlapping hits, and switching weapons during reload or death cannot leave old projectiles or listeners awarding duplicate cash.

## Build 06 | The Cardinal Sin interruption

Implement the shared system for seven selectable Sins. Leave individual powers and who earns activation open. Use a clearly marked Studio-only test rule and a removable temporary boost so the complete flow can be exercised now. Keep the selection, eligibility and effect replaceable independently.

karton-match owns one countdown and one activation winner per window. Freeze match time, active event time, movement, damage, firing and in-flight gameplay effects consistently. karton-characters provides a visible transformation. karton-presentation cuts the current music for the cinematic, shows the activating player to everyone and brings the same track back on the drop. No per-Sin music. Use an authorized high-energy pop track if available and a silent timing cue otherwise. The server ends the sequence on schedule even if a client disconnects or an asset fails.

Pass when simultaneous requests yield one cinematic and one boost, late joiners recover, and players regain control after a death, disconnect or failed camera transition. Resume earlier timers exactly once. Confirm boost expiry and reset on round change.

## Build 07 | Release rehearsal

Review the integrated game using karton-qa and send verified fixes to each responsible agent. Test fresh join, repeated respawn, FFA to TDM, event cleanup, Sin interruption during grapple, multi-hit rewards and late joins. Check performance on effects-heavy rounds, normal and ultrawide HUD layouts, missing assets and control recovery. Record client count, test duration and measurements when available.

Build a local release candidate. Report blockers, open design choices, remaining placeholder assets, any practice-only settings that must stay out of public play, and exactly what was tested. Do not publish.

## Repair prompt | Use after any failed test

Use the symptom, steps and Studio Output I supplied. Identify the first relevant error and owning system. Reproduce if possible. Fix the smallest underlying cause, check the adjacent movement, combat and respawn paths, rebuild and give me one exact retest. Keep unrelated tuning unchanged. If you cannot reproduce it, add focused Studio-only diagnostics and tell me which result will distinguish the likely causes. Stay on the current build.

