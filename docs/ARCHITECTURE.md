# Architecture

## Services and Controllers

- **Server** (`src/server/init.server.luau`) creates all remotes (`Shared.Net`) and then loads every ModuleScript in
  `src/server/Services`.
- **Client** (`src/client/init.client.luau`) loads every ModuleScript in `src/client/Controllers`.

Both use `Shared.Loader`. A module is a table with optional fields:

```lua
local MyService = { Priority = 50 } -- lower Priority initializes first (default 100)

function MyService.Init(registry)  -- called first on every module; don't yield
	OtherService = registry.OtherService
end

function MyService.Start()         -- called after all Inits, each in its own thread
end

return MyService
```

Adding a new system = dropping a new file in `Services/` or `Controllers/`. No registration needed.

## Communication

- Client ↔ server: `Shared.Net`. Every remote is declared by name in `src/shared/Net.luau`. The server is
  authoritative: always validate what the client sends.
- Module ↔ module on the same side: call through the registry, or expose a `Shared.Util.Signal` (e.g.
  `MatchService.PhaseChanged`).

## Data-driven content

All content and tuning lives in `src/shared/Config`:

| File | Add content by |
| --- | --- |
| `WeaponPacks/<Pack>.luau` | Adding a `WeaponDef` entry. New pack = new file in `WeaponPacks/`. |
| `GameModes.luau` | Adding a `GameModeDef`, then handling its rules in `GameModeService`. |
| `MatchEvents.luau` | Adding an event entry, then its effect in `MatchEventService`. |
| `Ultimates.luau` | Filling in each sin; effects go in `UltimateService` / `UltimateController`. |
| `Economy.luau` | Trickshot conditions, rewards and multipliers. |
| `Movement.luau` | Movement tuning numbers. |
| `Teams.luau` | Friendly (light blue) / Opponent (orange) colors. |

Shared data shapes are typed in `src/shared/Types.luau`.

## Team colors

Colors are relative to the viewer: each client paints its own team light blue and everyone else orange
(`CharacterTintController`). The server's `Teams` (Alpha/Bravo) are just for assignment.
