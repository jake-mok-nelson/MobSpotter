# MobSpotter

Lightweight World of Warcraft Forever addon (`## Interface: 16001`) providing a clickable and keybindable button to target configured mobs via `/targetexact`, play an alert sound, and mark them with a Raid Target or nameplate emblem.

## Features
- **Secure targeting, tap-skipping & cycling:** Out of combat, cycles through matching visible enemy nameplates while skipping mobs already tapped by another player (`UnitIsTapDenied`, enabled by default). Falls back to rotated `/cleartarget` + `/targetexact` (or `/target` for rows toggled to **Partial**) when no matching nameplate is visible. Marks targets with `/tm` safely outside combat lockdown.
- **Tracked Mobs panel:** Add mobs by typing a name or clicking **+ Target**, and toggle **Exact / Partial** per mob directly in the list.
- **Keybinding support:** Bind **MobSpotter → Find & Mark Mob** (`CLICK MobSpotterButton:LeftButton`).
- **Nameplate emblems & alert sound:** Marks tracked mobs on nameplates and plays an alert sound when spotted.
- **Draggable minimap icon** (supports round and square minimaps) and `MobSpotterDB` persistence.

## Slash Commands
- `/ms` or `/mobspotter` — Show available commands
- `/ms add [name]` — Add a mob by name or current target
- `/ms remove [name]` (or `/ms del`) — Remove a mob by name or current target
- `/ms list` — List tracked mobs, mark index, and sound state
- `/ms clear` — Clear all tracked mobs
- `/ms mark <1-8>` — Set Raid Target mark (1=Star .. 8=Skull)
- `/ms tapped [on|off]` — Toggle skipping mobs already tapped by another player (default: on)
- `/ms sound [on|off]` — Toggle or set the alert sound
- `/ms reset` — Reset button position
- `/ms test` — Run built-in self-tests and play alert sound

## Development
```bash
make test      # Run scripts/verify_addon.py and luacheck
make install   # Verify and sync MobSpotter/ to WoW Interface/AddOns/MobSpotter
make build     # Verify and package dist/MobSpotter-<version>.zip
make clean     # Remove dist/ and __pycache__/
```

## Releases & CurseForge Packaging
Releases run via `BigWigsMods/packager@v2.7.0` in [.github/workflows/ci-release.yml](.github/workflows/ci-release.yml) using `.pkgmeta` (`move-folders: MobSpotter/MobSpotter: MobSpotter` so the ZIP has a single top-level `MobSpotter/` folder).
- Push a new `## Version:` in `MobSpotter/MobSpotter.toc` to `main` (auto-creates an annotated `v<version>` tag) or push a `v*` tag directly.
- Requires the `CF_PROJECT_ID` repository variable (numeric CurseForge Project ID) and `CF_API_TOKEN` secret in GitHub Actions settings. Releases fail before tagging if `CF_PROJECT_ID` is missing or non-numeric. (Optional secrets: `WAGO_API_TOKEN`, `WOWI_API_TOKEN`.)
