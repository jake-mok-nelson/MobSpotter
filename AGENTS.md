# AGENTS.md

Instructions for coding agents working in this World of Warcraft addon repository.

## Repository Structure
- `MobSpotter/` — **Clean shipping addon folder.** Contains only `.toc`, `.lua`, `.xml`, `.tga`, `.blp`, `.ttf`, `.otf`, plus `OFL.txt`/`LICENSE*` if bundled. Never place scripts, screenshots, PNGs, JPGs, or scratch files here.
- `scripts/verify_addon.py` — Off-client verifier (stdlib only): clean folder, TOC `Interface`/`Version`, exact Linux casing, XML well-formedness, TGA headers, static TTF headers + `cmap` glyph coverage, Lua balance, and `16001` anti-patterns.
- `scripts/install.sh` — Safely syncs `MobSpotter/` to WoW `AddOns/MobSpotter` (refuses to target `AddOns/` directly or missing parent directories).
- `Makefile` — Auto-discovers `MobSpotter/MobSpotter.toc` (`test`, `install`, `build`, `clean`).
- `.luacheckrc` — Lua 5.1 lint config (auto-run by `make test` when `luacheck` is installed).
- `.pkgmeta` — `BigWigsMods/packager` config (`package-as: MobSpotter`, `move-folders: MobSpotter/MobSpotter: MobSpotter` to avoid double-nesting, and `ignore` list).
- `.github/workflows/ci-release.yml` — Runs `make test` first (fail fast), then headless `wowless` (`elune` taint-aware Lua 5.1; matches `ADDON_LOADED` `true|false` because of `Bindings.xml`) with per-ref `cancel-in-progress: true`. On `main` push with an unreleased `## Version:` (or manual `v*` tag push), resolves the CurseForge Project ID from `vars.CF_PROJECT_ID` (override) or `## X-Curse-Project-ID:` in `MobSpotter.toc` (before tagging), creates/pushes an annotated `v<version>` tag, and runs `BigWigsMods/packager` `v2.7.0` `release.sh -p "$CF_PROJECT_ID"` with shell-overridden `GITHUB_REF`/`GITHUB_REF_NAME` (prevents `Found future tag` skip) using `GH_API_TOKEN` + `CF_API_TOKEN` (optional: `WAGO_API_TOKEN`, `WOWI_API_TOKEN`).

## Commands
```bash
make test      # Run scripts/verify_addon.py (and luacheck if installed)
make install   # Verify and sync addon to WoW AddOns dir (DEST or WOW_ADDONS_DIR)
make build     # Verify and build dist/<AddonName>-<version>.zip
make clean     # Remove dist/ and __pycache__/
```
- **Reload vs restart:** `.lua`/`.xml` edits apply with `/reload`. Adding/modifying `.tga`, `.blp`, `.ttf`, or `.toc` requires a **full WoW client restart**.
- **Single source of truth for version:** Edit `## Version:` in `MobSpotter/MobSpotter.toc` only. `Makefile` reads the `.toc`, and pushing a new version to `main` automatically tags and publishes to CurseForge (`CF_PROJECT_ID=1893697`) and GitHub Releases (`MobSpotter-v<version>-forever.zip` + `release.json`).

## WoW (`16001` / 12.0-Engine) Guardrails
1. **Keep `SecureActionButtonTemplate` pure.** Never mix with `BackdropTemplate`, `SetMovable`, or drag handlers (attach secure child to a non-secure `holder` and use `HookScript`). Set `useOnKeyDown = false` and use numbered attributes (`type1`, `macrotext1`) when mixing mouse buttons. Defer secure attribute updates and show/hide during `InCombatLockdown()`.
2. **Never call `SetRaidTarget()`.** Emit `/tm [@target,exists,nodead] <mark>` inside `macrotext1` instead. Use `Interface\TargetingFrame\UI-RaidTargetingIcon_<1..8>` (not `SetRaidTargetIconTexture` alone).
3. **Guard secret values.** Wrap unit reads (`UnitName`, `UnitGUID`, `GetRaidTargetIndex`, `UnitIsTapDenied`) with `IsSecret`/`Plain` (`issecretvalue ~= nil and issecretvalue(v)`).
4. **WoW Forever (`wowf`) API & macro traps:** Call `C_NamePlate.GetNamePlates()` with 0 args. Use `/targetexact` for exact names and `/target` for prefix fallback on partial entries (substring matching runs on visible nameplates). Avoid `ipairs({ _G.Foo, _G.Bar })` nil-hole traps and `cond and boolExpr or true`.
5. **Textures & XML:** Use uncompressed 32-bit RGBA power-of-two `.tga` files and non-self-closing `<Binding ...></Binding>` tags in `Bindings.xml`.
6. **Exact Linux casing:** Match `.toc` and `MinimapIcon` paths identically.
7. **Self-tests:** Keep pure helpers covered by `RunSelfTest()` (`/ms test`), and run `make test` (`verify_addon.py` + `luacheck`) before pushing.
8. **Keep `AGENTS.md` accurate:** Update this file whenever drift is found between it and the repo, workflow, or CI behavior.
