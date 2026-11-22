---
purpose: Design spec for kitty-configurator, a Tk slider tool that live-tunes the active kitty CRT shader config
updated: 2026-11-04
status: active
applies-to:
  - ~/Scripts/Tk/kitty-configurator/kitty-configurator
  - ~/.config/kitty/kitty.conf and the CRT configs it includes
  - ~/.config/kitty/shaders/*.pipeline, *.slang
---

# kitty-configurator design

> One-file Python 3 / Tk (stdlib only) GUI. Sliders and color pickers write straight into the **currently active** kitty CRT config and its shader pipeline, then send `SIGUSR1` so kitty reloads live. Configs can be switched and cloned ("Save as…") from the tool.

## Verified facts (kitty 0.50.0)

| Fact | Source |
|---|---|
| `kill -USR1` on kitty reloads config, including recompiling shaders with new `var` values | Live probe 2026-11-04: `VIGNETTE = 3.0` applied instantly |
| `var <type> <NAME> = <value>` in a `.pipeline` replaces `static const <type> <NAME>` in the shader before compile | `~/.local/kitty.app/share/doc/kitty/html/_sources/custom-shaders.rst.txt:279` |
| Supported `var` types include `float`, `float3`; float3 syntax `float3(r, g, b)`, **linear RGB** | same doc, lines 81, 142, 284 |
| Pipeline-level `var` applies to all groups; group-level `var` wins on conflict | same doc, line 287 |
| `kitty @` needs a tty or `listen_on`; not used by this tool | Probe: `open /dev/tty: no such device` |

## Files

| Path | Role |
|---|---|
| `~/Scripts/Tk/kitty-configurator/kitty-configurator` | The tool (executable, `#!/usr/bin/env python3`) |
| `~/local/bin/kitty-configurator` | `ln -s` to the above |
| `~/.config/kitty/kitty.conf` | Root config; holds the `include` of the active CRT config |
| `~/.config/kitty/NAME.conf` | Active CRT config: the last file in the include chain containing `custom_shaders NAME` |
| `~/.config/kitty/shaders/NAME.pipeline` | Pipeline of the active CRT config; tool writes `var` lines here |
| `~/.config/kitty/shaders/X.slang` | Shader(s) named by `shaders X` lines in the pipeline; read-only for the tool (defaults source) |

## Phosphor afterglow (shader-side, added 2026-11-20)

`retro-green.pipeline` runs `phosphor-decay.slang` before `retro-green.slang`: pixels that go dark fade out over `PERSISTENCE` ms using kitty's `persist` texture (previous frame). The tool needs no special handling: `detect` merges consts from every `shaders` token, so `PERSISTENCE` appears as a slider (range in the table below). Pipeline layout and kitty constraints: `CLAUDE.md` → "Phosphor afterglow".

## One-time shader edit (not part of the tool)

Add to `~/.config/kitty/shaders/retro-green.slang`:

```slang
static const float CONTRAST = 1.0f;        // pivot 0.5
static const float BRIGHTNESS = 1.0f;
```

Insert after the vignette line (`col *= 1.0f - VIGNETTE * ...;`), before `col = max(col, float3(0.0f));`:

```slang
    col = (col - 0.5f) * CONTRAST + 0.5f;
    col *= BRIGHTNESS;
```

## Detection

1. Read `kitty.conf`; follow uncommented `include PATH` lines recursively (paths relative to `~/.config/kitty`).
2. The last file containing an uncommented `custom_shaders NAME` is the active config.
3. Pipeline = `shaders/NAME.pipeline`; shaders = every `shaders X` token in it → `shaders/X.slang`.
4. Defaults = regex over each `.slang`: `^static const (float|float3) (\w+) = (.+?);` (strip `f` suffixes; parse `float3(a, b, c)`).
5. Current values = defaults overlaid with matching `var` lines found anywhere in the pipeline.

Error: no active config, missing pipeline/slang, or zero parseable consts → error dialog, exit, nothing written.

## Write rules

- **Owned `var` lines**: uncommented `var float|float3 NAME ...` where `NAME` is a parsed const. On every write, delete all owned lines, then insert owned lines (only values ≠ default) immediately before the first `startgroup`. Every other line (comments, `int`/`bool` vars, unknown names) is preserved in place.
- Formats: `var float NAME = %.6g` and `var float3 NAME = float3(%.6g, %.6g, %.6g)`.
- **Conf keys** (`font_size`, `foreground`, `background`, `cursor`, `cursor_text_color`, `selection_foreground`, `selection_background`): replace every uncommented `^\s*KEY\s+` line in the active conf; if none, append `KEY VALUE`. Keys missing from the active conf show as "unset" until set.
- All writes atomic: temp file in the same dir, then `os.replace`.
- **Reload**: debounced 200 ms after the last change (Tk `after`/`after_cancel`), write files, then `pkill -USR1 -x kitty`.

## UI

| Area | Content |
|---|---|
| Top row | Config dropdown, **Save as…**, **Revert**, **Defaults**, status label |
| Sliders | `font_size` (8–40, step 0.5), then one per `float` const in source order |
| Colors | One button per `float3` const (Tk `colorchooser`, sRGB↔linear conversion); one button per conf color key (hex) |

Slider ranges (unknown consts fall back to `0 … max(1, 2×default)`, step = range/200):

| Const | Range | Step |
|---|---|---|
| CURVATURE | 0–1.5 | 0.01 |
| MARGIN | 0–0.05 | 0.001 |
| CORNER_RADIUS | 0–100 | 1 |
| SATURATION | 0–1 | 0.01 |
| GLOW_RADIUS | 0–20 | 0.5 |
| GLOW_STRENGTH | 0–2 | 0.01 |
| AMBIENT | 0–0.1 | 0.001 |
| SCANLINES | 0–1 | 0.01 |
| SCAN_PERIOD | 1–8 | 0.5 |
| NOISE | 0–0.5 | 0.005 |
| FLICKER | 0–0.2 | 0.005 |
| VIGNETTE | 0–1.5 | 0.01 |
| CONTRAST | 0.5–2 | 0.01 |
| BRIGHTNESS | 0.2–2 | 0.01 |
| PERSISTENCE (ms, `phosphor-decay.slang`) | 0–500 | 10 |

## Actions

| Action | Behavior |
|---|---|
| Revert | Restore launch-time contents of `kitty.conf`, the active conf, and its pipeline (in-memory snapshot); reload. Files created by Save as are not deleted |
| Defaults | Remove all owned `var` lines from the active pipeline; conf untouched; reload |
| Switch (dropdown) | Lists top-level `~/.config/kitty/*.conf` containing `custom_shaders`. In `kitty.conf` only: comment out `include` lines targeting other listed configs, uncomment (or append `include ./NEW.conf`) the selected one. Reload, re-detect; if active ≠ selected (include nested elsewhere) → error, user fixes by hand |
| Save as… | Name must match `^[A-Za-z0-9_-]+$` and not exist. Copy active conf → `NEW.conf` with `custom_shaders NEW`; copy pipeline → `shaders/NEW.pipeline` (keeps its `shaders X` lines, so `.slang` stays shared); switch to `NEW` |

## Error handling

| Case | Behavior |
|---|---|
| No active CRT config / missing files | Error dialog, exit |
| `pkill` matches no process | Status label warning; files still written |
| Bad shader edit by hand → compile failure | Kitty keeps last good shader; tool does nothing |
| Save as name invalid or exists | Dialog, nothing written |

## Testing

- `kitty-configurator --selftest`: `assert`-based checks on pure functions using temp dirs — const parsing, owned-`var` rewrite (preserves foreign lines), conf key replace/append, sRGB↔linear round-trip, include-chain detection (last match wins, commented includes ignored).
- Manual: drag a slider → kitty updates; Revert → `diff` against pre-launch copies shows no change.

## Out of scope

- `int`/`bool`/`float2`/`float4` consts in the UI
- Editing `.slang` from the tool
- Multiple kitty instances using different configs (`SIGUSR1` hits all)
- Managing includes outside `kitty.conf`
