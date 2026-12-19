# To do

Target: playable release by **Sunday, December 20, 2026**.

## Needs a decision from Sveneke
- [ ] Which weapons are in each pack (Conventional, Explosive, Magical, Sci-Fi) for launch
- [ ] Effects of the Seven Cardinal Sins ultimates and the shared countdown length
- [ ] Which random match events ship first
- [ ] Map(s) for launch
- [ ] Controls (slide / grapple / ultimate keys, mobile + controller support)

## Build 01 follow-ups
- [x] Solo F5 playtest (Sven, 2026-12-19): rifle, kills and the grapple-release bonus work
- [ ] Two-client Server & Clients playtest
- [ ] Decide: can one grapple release pay the bonus on several airborne kills?

## Build 02 input: Sven's Build 01 playtest notes (2026-12-19)
- Low frame rate during play (measure first: which scene, FPS, MicroProfiler).
- Falling is very fast and gravity feels too strong, so the grapple-release kill is hard to pull off.
- Sven calls these details; the core loop works.

## Build 02 open questions for Sven
- [ ] Uniform Karton body for everyone, or keep players' own avatar clothes and accessories (`CharacterLook.UseAvatarLook`)
- [ ] Shot sound: needs an authorized gunshot sound (currently silent)

## Next builds (see KARTON-BUILDS.md)
- [ ] Build 02: code done, needs Sven's Studio playtest (README "Build 02 playtest")
- [ ] Build 03: TDM alongside FFA, ally/opponent views
- [ ] Build 04: events and route-changing destruction
- [ ] Build 05: explosive, magic and sci-fi weapons
- [ ] Build 06: Cardinal Sin interruption
- [ ] Build 07: release rehearsal

## Movement
- [ ] Server-side movement speed sanity checks

## Weapons
- [ ] Lag compensation
- [ ] Projectiles + explosions

## Match & modes
- [ ] TDM win condition (FFA done in Build 01)
- [ ] Fast match transitions with brainrot comedic bits
- [ ] Scoreboard

## Systems
- [ ] More trickshots (slide, wallrun, long shot) on top of the Build 01 grapple-release bonus
- [ ] Match event effects
- [ ] Ultimates: countdown, selection UI, cinematic activation, music drop, boosts
- [ ] Destructible environment
- [ ] Data saving (money, unlocks)

## Art & audio
- [ ] Lanky custom characters + movement animations
- [ ] Music + SFX
- [ ] Real HUD / UI design
