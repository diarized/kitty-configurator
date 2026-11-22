# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Single-file Python 3 / Tk GUI (`kitty-configurator`, stdlib only, no build, no deps) that live-tunes the **active** kitty CRT shader config: sliders and color pickers write into `~/.config/kitty/*` and send `SIGUSR1` to kitty to reload. Design spec: `docs/superpowers/specs/2026-11-04-kitty-configurator-design.md` (source of truth for behavior, slider ranges, write rules, out-of-scope list).

## Commands

| Task | Command |
|---|---|
| Run all tests | `./kitty-configurator --selftest` |
| Run one test | `python3 -B -c 'import importlib.machinery as m; t=m.SourceFileLoader("kc","./kitty-configurator").load_module(); t.test_detect()'` |
| Launch GUI | `./kitty-configurator` (also symlinked as `~/local/bin/kitty-configurator`) |

- Tests are `assert`-based functions registered with `@test` at the bottom of the script, using temp dirs. No pytest. Add new tests the same way.
- GUI launch **writes to the real `~/.config/kitty`** and signals every running kitty on any change. Never launch it to "verify" without the user's consent; prefer selftest.

## Architecture

The script is split by `# === core ===`, `# === ui ===`, `# === selftest ===` markers. Core is pure/file-level functions; `App` only wires them to Tk.

Data flow:

1. `detect(cfgdir)` — flattens `kitty.conf` following uncommented `include`s (paths relative to `cfgdir`, not the including file; cycle-safe). The **last** `custom_shaders NAME` wins → active conf file, `shaders/NAME.pipeline`, and every `shaders X` token → `shaders/X.slang`. Returns `Active(name, conf, pipeline, consts, flat)`.
2. `parse_consts` — `static const float|float3` in `.slang` are the tunable parameters and their defaults. **Adding a const to the shader automatically adds a slider/color button**; known names get ranges from `RANGES`, others fall back to `slider_range()`.
3. `current_values` — defaults overlaid with `var` lines from the pipeline.
4. `rewrite_pipeline` — the tool "owns" `var float|float3 NAME` lines whose NAME is a parsed const: deletes all of them and re-inserts only non-default values before the first `startgroup`. All other lines are preserved. Comparison is on formatted `%.6g` strings, not floats.
5. Conf color/font keys go through `conf_get`/`conf_set` on the active conf file only.
6. `App.apply` (debounced 200 ms) → `atomic_write` → `pkill -USR1 -x kitty`.

Key invariants:

- `float3` consts are **linear RGB**; color pickers convert via `hex_to_linear3`/`linear3_to_hex` (sRGB transfer).
- `App.write` snapshots each file's original content on first touch; **Revert** restores those snapshots. Files created by Save as are not deleted.
- Switching configs edits `include` lines in `kitty.conf` only (`switch_include`); on detect failure it rolls `kitty.conf` back.
- `atomic_write` = temp file + `os.replace`; follows symlinks and preserves mode.

## `config/kitty/` is the live config

`~/.config/kitty/retro-green.conf`, `~/.config/kitty/shaders/retro-green.{pipeline,slang}` and `~/.config/kitty/shaders/phosphor-decay.slang` are **symlinks into this repo's `config/kitty/`**. Consequences:

- Editing those repo files edits the live kitty config; the GUI's writes land here too (`atomic_write` resolves symlinks via `realpath`), so they show up in `git status`.
- Use symlinks, not hardlinks, for any further linked files: `os.replace` (and many editors) swap the inode and silently break hardlinks.
- Configs created by Save as… land in `~/.config/kitty/` as plain files, not in the repo.

## Phosphor afterglow (`retro-green.pipeline`)

Pixels that go dark (deleted text, cursor blink, scrolled-away lines) leave a trace that fades out over `PERSISTENCE` ms (const in `phosphor-decay.slang`, 0 = off, slider 0–500). New pixels light up instantly. The pipeline declares `textures persist` and runs three groups:

| Group | Shader | Output | Does |
|---|---|---|---|
| 0 | `phosphor-decay` | backbuffer | `max(now, persist · e^(-3·dt/PERSISTENCE) − 1/255)` → ~5% left after `PERSISTENCE` ms |
| 1 | `phosphor-decay` | `persist` | copies the decayed frame for the next frame (`t.group == 1` branch) |
| 2 | `retro-green` | backbuffer | CRT effect on the decayed frame, so text and glow fade together |

Constraints behind this layout (verified on kitty 0.51):

- A group cannot sample the texture it writes; kitty silently substitutes the backbuffer. Hence the separate copy group.
- The decay logic must stay out of `retro-green.slang`: kitty applies `pointer_map` from every always-on full-screen group, so it would warp mouse coordinates twice.
- `dt` comes from `d.time_since_last_render`; the `−1/255` keeps an 8-bit `persist` texture from sticking at a faint ghost.
- The fade only advances while kitty redraws: `animation_step 16` (60 fps) keeps it smooth; `0` freezes the trace until the next content change.
- `rewrite_pipeline` re-inserts `var` lines right before the first `startgroup`, so after a GUI save `textures persist` ends up above the `var` block. Harmless: both are top-level directives.
