# Karton

A fast, chaotic, competitive multiplayer movement shooter for Roblox.

- Roblox place: https://www.roblox.com/games/136107022757009/ (place ID `136107022757009`)
- Code lives in this repo and is synced into Roblox Studio with [Rojo](https://rojo.space).
- Docs: [Features](docs/FEATURES.md) · [To do](docs/TODO.md) · [Known issues](docs/KNOWN_ISSUES.md) · [Architecture](docs/ARCHITECTURE.md)

## One-time setup (Windows)

1. **Roblox Studio**: install from https://create.roblox.com/ and sign in with the account that owns the Karton place.
2. **Git**: install from https://git-scm.com/download/win (default options are fine).
3. **Clone this repo** (in PowerShell):
   ```powershell
   cd $HOME\OneDrive\Desktop
   git clone https://github.com/Sveneke/Karton.git
   cd Karton
   ```
   If you already have a `Karton` folder there, clone into it or pick another folder name.
4. **Rokit** (installs Rojo, Selene and StyLua at the exact versions in `rokit.toml`). In PowerShell:
   ```powershell
   Invoke-RestMethod https://raw.githubusercontent.com/rojo-rbx/rokit/main/scripts/install.ps1 | Invoke-Expression
   ```
   Close and reopen PowerShell, then in the repo folder run:
   ```powershell
   rokit install
   rojo --version
   ```
   `rojo --version` should print `Rojo 7.8.1`. If Rokit asks whether to trust the tools, answer yes.
5. **Rojo Studio plugin**: run
   ```powershell
   rojo plugin install
   ```
   then restart Studio. (Alternative: install "Rojo" by "rojo-rbx" from the Creator Store toolbox.)
6. **Editor (recommended)**: [VS Code](https://code.visualstudio.com/). When you open the folder it will suggest the
   Rojo, Luau LSP, StyLua and Selene extensions; accept them.

## Daily workflow: sync and playtest

1. In PowerShell, from the repo folder:
   ```powershell
   rojo serve
   ```
   Leave this window open. It prints `Rojo server listening on port 34872`.
2. In Roblox Studio, open the Karton place (File → Open from Roblox, or from the Creations page → Edit in Studio).
3. Open the **Plugins** tab → **Rojo** → click **Connect** (default `localhost:34872`).
   Rojo will show the changes it is about to apply; accept them. From now on, saving a file in this repo updates Studio
   instantly.
4. Press **Play** (F5) to playtest solo, or **Test → Clients and Servers** with 2+ players to test multiplayer.
5. Open **View → Output** to see the `[Karton]` log lines (e.g. `Server: loaded N modules`).
6. When you're happy, **File → Publish to Roblox** (Alt+P) to push the synced place live.

Rojo only manages the scripts listed in `default.project.json` (ReplicatedStorage.Shared,
ServerScriptService.Server, StarterPlayerScripts.Client). Maps, models and anything else you build in
Studio stay in the place file and are saved by publishing from Studio.

### Quick sync check

After connecting and pressing Play you should see, in Output:

- `[Karton] Server: loaded 8 modules`
- `[Karton] Client: loaded 7 modules`
- a phase banner at the top of the screen counting down (`Intermission | 8`)
- holding **Left Shift** makes you run faster (sprint)

If any of that is missing, check [Known issues](docs/KNOWN_ISSUES.md) and send the Output text.

## Command-line tools

| Command | What it does |
| --- | --- |
| `rojo serve` | Live-sync the code into Studio |
| `rojo build -o Karton.rbxl` | Build a standalone place file (scripts only) |
| `stylua src` | Format all Luau code |
| `selene src` | Lint all Luau code |
| `rojo sourcemap -o sourcemap.json` | Sourcemap for Luau LSP (the VS Code extension does this for you) |

## Repo layout

```
default.project.json      Rojo project: maps folders to the Roblox DataModel
rokit.toml                Pinned tool versions
src/
  shared/   -> ReplicatedStorage.Shared       (code + config used by server and client)
  server/   -> ServerScriptService.Server     (Services: authoritative game logic)
  client/   -> StarterPlayerScripts.Client    (Controllers: input, camera, UI, effects)
docs/                     Features, to-do list, known issues, architecture notes
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how Services/Controllers fit together and how to add new
weapons, game modes, events and ultimates.
