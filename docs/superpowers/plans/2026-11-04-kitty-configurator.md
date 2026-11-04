---
purpose: Task-by-task implementation plan for kitty-configurator
updated: 2026-11-04
status: active
applies-to:
  - ~/Scripts/Tk/kitty-configurator/kitty-configurator
  - ~/.config/kitty/shaders/retro-green.slang
---

# kitty-configurator Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A single-file Python/Tk tool whose sliders and color pickers write into the active kitty CRT config and shader pipeline, then `SIGUSR1` kitty to apply the change live.

**Architecture:** One executable script with three sections. `# === core ===` holds pure functions for parsing, rewriting and detection, plus file ops. `# === ui ===` holds the Tk `App` class. `# === selftest ===` holds `assert`-based tests registered with `@test` and run by `--selftest`. The UI keeps nothing between runs: every switch, revert or defaults action re-detects from disk and rebuilds the widgets.

**Tech Stack:** Python 3.14 (stdlib only: `re`, `os`, `glob`, `tempfile`, `subprocess`, `contextlib`, `collections`, `tkinter`), Tk 8.6, kitty 0.50.0.

**Spec:** `docs/superpowers/specs/2026-11-04-kitty-configurator-design.md`

## Global Constraints

- Stdlib only. No pip packages.
- One file: `~/Scripts/Tk/kitty-configurator/kitty-configurator`, shebang `#!/usr/bin/env python3`, executable.
- Never call `kitty @`. Reload only with `pkill -USR1 -x kitty`.
- Every write is atomic: a temp file in the same directory, then `os.replace`. Symlinks are followed and file mode is kept (`kitty.conf` is `0640` on this machine).
- Owned `var` formats, verbatim: `var float NAME = %.6g` and `var float3 NAME = float3(%.6g, %.6g, %.6g)`.
- Owned `var` lines go immediately before the first `startgroup`. Only values that differ from the default are written.
- Debounce: write and reload 200 ms after the last change.
- Save-as names must match `^[A-Za-z0-9_-]+$`.
- Config dir: `~/.config/kitty`. Include paths resolve relative to it.

## Deviations from the spec (decided while writing this plan)

| Spec says | Plan does | Why |
|---|---|---|
| Revert restores a *launch-time* snapshot of 3 files | Snapshot each file the first time the tool writes it (`App.write`) | Also covers configs switched to mid-session, and it is the same data for the launch-time files |
| `font_size` is "unset" when it is missing from the active conf | The slider label says `(unset)`, and the slider starts at the effective value from the include chain (18 today), falling back to 11 | A slider needs a position. Starting at 11 would jump the font on the first drag |
| — | Slider callbacks ignore changes smaller than `step/2` | Tk fires `command` and rounds values on creation. Without the guard, opening the tool would write files |
| — | Conf color buttons accept non-hex values (`none`) and open the picker with no initial color | `colorchooser` raises `TclError` on `initialcolor="none"` |

## File map

| Path | Task | Role |
|---|---|---|
| `~/.config/kitty/shaders/retro-green.slang` | 1 | Add `CONTRAST`, `BRIGHTNESS` (outside the repo, not committed) |
| `kitty-configurator` | 2–5 | The tool |
| `~/local/bin/kitty-configurator` | 5 | Symlink |

---

### Task 1: Shader CONTRAST/BRIGHTNESS consts (one-time manual edit)

**Files:**
- Modify: `~/.config/kitty/shaders/retro-green.slang:24` (const block) and `:99-101` (after the vignette)

**Interfaces:** Produces the consts `CONTRAST` and `BRIGHTNESS` (float). Task 5 gives them the slider ranges 0.5–2 and 0.2–2.

- [ ] **Step 1: Back up**

```bash
cp ~/.config/kitty/shaders/retro-green.slang ~/.config/kitty/shaders/retro-green.slang.bak-20261104
```

- [ ] **Step 2: Add the consts after `static const float VIGNETTE = 0.45f;` (line 24)**

```slang
static const float CONTRAST = 1.0f;        // pivot 0.5
static const float BRIGHTNESS = 1.0f;
```

- [ ] **Step 3: Apply them after the vignette line, before `col = max(col, float3(0.0f));`**

Resulting region:

```slang
    // vignette
    col *= 1.0f - VIGNETTE * pow(saturate(length(cc) * 1.35f), 3.0f);

    col = (col - 0.5f) * CONTRAST + 0.5f;
    col *= BRIGHTNESS;

    col = max(col, float3(0.0f));
```

- [ ] **Step 4: Verify the shader compiles and the consts take effect**

Add `var float BRIGHTNESS = 0.3` as the first line of `~/.config/kitty/shaders/retro-green.pipeline`, then run `pkill -USR1 -x kitty`.
Expected: the kitty window dims visibly. If nothing changes, compilation failed and kitty kept the old shader, so recheck the edit.
Then delete that line and run `pkill -USR1 -x kitty` again. Expected: normal brightness.

No commit: the file is outside the repo.

---

### Task 2: Script skeleton, selftest harness, pipeline parse/rewrite

**Files:**
- Create: `kitty-configurator`

**Interfaces:**
- Produces:
  - `read(path) -> str`
  - `parse_value(typ: str, src: str) -> float | tuple[float, float, float] | None`
  - `parse_consts(text) -> dict[str, tuple[str, value]]`, insertion-ordered, `{"CURVATURE": ("float", 0.3), ...}`
  - `current_values(pipeline_text, consts) -> dict[str, value]`
  - `fmt_var(typ, name, value) -> str`
  - `rewrite_pipeline(text, consts, vals) -> str`
  - `VAR_RE`, the selftest harness (`TESTS`, `@test`, `selftest()`)

- [ ] **Step 1: Create the file with the harness and failing tests**

```python
#!/usr/bin/env python3
"""kitty-configurator: live-tune the active kitty CRT shader config.

Spec: docs/superpowers/specs/2026-11-04-kitty-configurator-design.md
Run `kitty-configurator --selftest` for the pure-function checks.
"""
import contextlib
import glob
import os
import re
import subprocess
import sys
import tempfile
from collections import namedtuple

CFG = os.path.expanduser("~/.config/kitty")

# === core ===

# === ui ===

# === selftest ===
TESTS = []


def test(fn):
    TESTS.append(fn)
    return fn


def selftest():
    for fn in TESTS:
        fn()
        print("ok", fn.__name__)
    print(f"{len(TESTS)} passed")


SLANG = """\
static const float CURVATURE = 0.30f;      // bulge
static const float3 PHOSPHOR = float3(0.045f, 0.80f, 0.20f);
static const int STEPS = 4;
static const float BROKEN = 1.0f + X;
"""

PIPE = """\
# comment
#   var float CURVATURE = 0.4
var int STEPS = 8
var float CURVATURE = 0.5
var float UNKNOWN = 2

startgroup
    var float3 PHOSPHOR = float3(1, 0, 0)
    shaders retro-green
endgroup
"""


@test
def test_parse_consts():
    c = parse_consts(SLANG)
    assert c == {"CURVATURE": ("float", 0.3), "PHOSPHOR": ("float3", (0.045, 0.8, 0.2))}, c
    assert list(c) == ["CURVATURE", "PHOSPHOR"]


@test
def test_current_values():
    c = parse_consts(SLANG)
    assert current_values(PIPE, c) == {"CURVATURE": 0.5, "PHOSPHOR": (1.0, 0.0, 0.0)}
    assert current_values("startgroup\nendgroup\n", c) == {"CURVATURE": 0.3, "PHOSPHOR": (0.045, 0.8, 0.2)}


@test
def test_rewrite_pipeline():
    c = parse_consts(SLANG)
    vals = {"CURVATURE": 0.3, "PHOSPHOR": (1.0, 0.0, 0.0)}  # CURVATURE == default -> dropped
    out = rewrite_pipeline(PIPE, c, vals)
    assert out == """\
# comment
#   var float CURVATURE = 0.4
var int STEPS = 8
var float UNKNOWN = 2

var float3 PHOSPHOR = float3(1, 0, 0)
startgroup
    shaders retro-green
endgroup
""", out
    assert rewrite_pipeline(out, c, vals) == out  # idempotent
    defaults = {n: d for n, (_, d) in c.items()}
    assert "var float CURVATURE" not in rewrite_pipeline(PIPE, c, defaults)
    assert rewrite_pipeline(PIPE, c, {**defaults, "CURVATURE": 0.75}).count("var float CURVATURE = 0.75") == 1
    assert fmt_var("float", "X", 1e-05) == "var float X = 1e-05"


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        selftest()
    else:
        sys.exit("usage: kitty-configurator --selftest")
```

```bash
chmod +x kitty-configurator
```

- [ ] **Step 2: Run, expect failure**

Run: `./kitty-configurator --selftest`
Expected: `NameError: name 'parse_consts' is not defined`

- [ ] **Step 3: Implement. Insert directly under `# === core ===`**

```python
CONST_RE = re.compile(r"^static const (float|float3) (\w+) = (.+?);", re.M)
VAR_RE = re.compile(r"^\s*var\s+(float3?)\s+(\w+)\s*=\s*(.+?)\s*$")
STARTGROUP_RE = re.compile(r"^\s*startgroup\b")


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def parse_value(typ, src):
    """'0.30f' -> 0.3; 'float3(a, b, c)' -> (a, b, c); None if unparseable."""
    src = src.strip()
    try:
        if typ == "float":
            return float(src.rstrip("fF"))
        parts = [float(p.strip().rstrip("fF")) for p in re.fullmatch(r"float3\((.*)\)", src)[1].split(",")]
        return tuple(parts) if len(parts) == 3 else None
    except (ValueError, TypeError):  # TypeError: fullmatch returned None
        return None


def parse_consts(text):
    """Ordered {NAME: (type, default)} for parseable float/float3 static consts."""
    out = {}
    for typ, name, src in CONST_RE.findall(text):
        v = parse_value(typ, src)
        if v is not None:
            out.setdefault(name, (typ, v))
    return out


def current_values(text, consts):
    """Defaults overlaid with matching `var` lines anywhere in the pipeline."""
    vals = {n: d for n, (_, d) in consts.items()}
    for line in text.splitlines():
        m = VAR_RE.match(line)
        if m and m[2] in consts:
            v = parse_value(consts[m[2]][0], m[3])
            if v is not None:
                vals[m[2]] = v
    return vals


def fmt_var(typ, name, v):
    if typ == "float":
        return f"var float {name} = {v:.6g}"
    return "var float3 {} = float3({:.6g}, {:.6g}, {:.6g})".format(name, *v)


def rewrite_pipeline(text, consts, vals):
    """Drop every owned var line; re-insert non-default ones before the first startgroup."""
    keep = [l for l in text.splitlines() if not ((m := VAR_RE.match(l)) and m[2] in consts)]
    owned = [fmt_var(t, n, vals[n]) for n, (t, d) in consts.items()
             if fmt_var(t, n, vals[n]) != fmt_var(t, n, d)]  # compare formatted: no float-eq noise
    i = next((i for i, l in enumerate(keep) if STARTGROUP_RE.match(l)), len(keep))
    keep[i:i] = owned
    return "\n".join(keep) + "\n"
```

- [ ] **Step 4: Run, expect pass**

Run: `./kitty-configurator --selftest`
Expected: `ok` for the 3 tests, then `3 passed`

- [ ] **Step 5: Commit**

```bash
git add kitty-configurator
git commit -m "feat: pipeline const parsing and owned-var rewrite with selftest"
```

---

### Task 3: Conf keys, include-chain detection, config switching, color conversion

**Files:**
- Modify: `kitty-configurator` (append to the core section, just above `# === ui ===`; append tests just above `if __name__`)

**Interfaces:**
- Consumes: `read`, `parse_consts` (Task 2)
- Produces:
  - `HEX_RE`
  - `conf_get(lines: list[str], key) -> str | None` (last uncommented value)
  - `conf_set(text, key, value) -> str`
  - `flatten(path, cfgdir, seen=None) -> list[tuple[str, str]]` (`(file, line)`, includes expanded)
  - `class DetectError(Exception)`
  - `Active = namedtuple("Active", "name conf pipeline consts flat")`, where `flat` is a list of line strings
  - `detect(cfgdir=CFG) -> Active`, raises `DetectError`
  - `list_crt_configs(cfgdir) -> list[str]` (sorted stems)
  - `switch_include(text, cfgdir, names, selected) -> str`
  - `srgb_to_linear(c)`, `linear_to_srgb(c)`, `hex_to_linear3(h) -> tuple`, `linear3_to_hex(v) -> str`

- [ ] **Step 1: Add failing tests (above `if __name__`)**

```python
def _tree(root, files):
    for rel, text in files.items():
        p = os.path.join(root, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)


@test
def test_conf_get_set():
    text = "cursor #111111\ncursor_text_color #000000\n# cursor #999999\n  cursor #222222\n"
    assert conf_get(text.splitlines(), "cursor") == "#222222"
    assert conf_get(text.splitlines(), "foreground") is None
    assert conf_set(text, "cursor", "#abcdef") == \
        "cursor #abcdef\ncursor_text_color #000000\n# cursor #999999\ncursor #abcdef\n"
    assert conf_set("a 1\n", "font_size", "14") == "a 1\nfont_size 14\n"


@test
def test_color_roundtrip():
    for h in ("#000000", "#ffffff", "#3ce77a", "#3cff7a", "#010203", "#808080"):
        assert linear3_to_hex(hex_to_linear3(h)) == h, h
    assert linear3_to_hex((0.045, 0.8, 0.2)) == "#3ce77a"
    assert linear3_to_hex((2.0, -1.0, 0.0)) == "#ff0000"  # clamped


@test
def test_detect():
    with tempfile.TemporaryDirectory() as d:
        _tree(d, {
            "kitty.conf": "include ./a.conf\n# include ./c.conf\ninclude sub/n.conf\nfont_size 18\n",
            "a.conf": "custom_shaders aaa\n",
            "sub/n.conf": "include ./b.conf\n",  # relative to cfgdir, not to sub/
            "b.conf": "custom_shaders bbb\nforeground #111111\n",
            "c.conf": "custom_shaders ccc\n",
            "shaders/bbb.pipeline": "startgroup\n  shaders s1 s2  # two\nendgroup\n",
            "shaders/s1.slang": "static const float A = 1.0f;\n",
            "shaders/s2.slang": "static const float A = 9.0f;\nstatic const float3 C = float3(1.0f, 0.5f, 0.0f);\n",
        })
        a = detect(d)
        assert a.name == "bbb" and a.conf == os.path.join(d, "b.conf"), a
        assert a.pipeline == os.path.join(d, "shaders", "bbb.pipeline")
        assert a.consts == {"A": ("float", 1.0), "C": ("float3", (1.0, 0.5, 0.0))}, a.consts
        assert conf_get(a.flat, "font_size") == "18" and conf_get(a.flat, "foreground") == "#111111"
        os.remove(os.path.join(d, "shaders", "s2.slang"))
        try:
            detect(d)
            raise AssertionError("expected DetectError")
        except DetectError as e:
            assert "s2.slang" in str(e)
        _tree(d, {"kitty.conf": "font_size 1\n"})
        try:
            detect(d)
            raise AssertionError("expected DetectError")
        except DetectError:
            pass


@test
def test_list_and_switch():
    with tempfile.TemporaryDirectory() as d:
        _tree(d, {"kitty.conf": "", "a.conf": "custom_shaders a\n", "b.conf": "  custom_shaders b\n",
                  "plain.conf": "font_size 9\n", "c.conf": "#custom_shaders c\n"})
        names = list_crt_configs(d)
        assert names == ["a", "b"], names
        kc = "# include ./b.conf\ninclude ./a.conf\ninclude ./plain.conf\n# include files like this\n"
        assert switch_include(kc, d, names, "b") == \
            "include ./b.conf\n# include ./a.conf\ninclude ./plain.conf\n# include files like this\n"
        assert switch_include("include ./a.conf\n", d, names, "b") == "# include ./a.conf\ninclude ./b.conf\n"
```

- [ ] **Step 2: Run, expect failure**

Run: `./kitty-configurator --selftest`
Expected: 3 × `ok`, then `NameError: name 'conf_get' is not defined`

- [ ] **Step 3: Implement (append to core, above `# === ui ===`)**

```python
HEX_RE = re.compile(r"#[0-9a-fA-F]{6}")
INCLUDE_RE = re.compile(r"^\s*include\s+(\S+)")
INCLUDE_ANY_RE = re.compile(r"^(\s*)(#\s*)?include\s+(\S+)")
SHADER_KEY_RE = re.compile(r"^\s*custom_shaders\s+(\S+)")
Active = namedtuple("Active", "name conf pipeline consts flat")


class DetectError(Exception):
    pass


def _key_re(key):
    return re.compile(rf"^\s*{re.escape(key)}\s+(.*?)\s*$")


def conf_get(lines, key):
    """Last uncommented value of KEY in lines, or None."""
    r, v = _key_re(key), None
    for line in lines:
        if m := r.match(line):
            v = m[1]
    return v


def conf_set(text, key, value):
    """Replace every uncommented KEY line; append if none."""
    r, out, hit = _key_re(key), [], False
    for line in text.splitlines():
        if r.match(line):
            line, hit = f"{key} {value}", True
        out.append(line)
    if not hit:
        out.append(f"{key} {value}")
    return "\n".join(out) + "\n"


def _resolve(cfgdir, inc):
    return os.path.normpath(os.path.join(cfgdir, os.path.expanduser(inc)))


def flatten(path, cfgdir, seen=None):
    """[(file, line)] of path with uncommented includes expanded in place (cycle-safe)."""
    seen = set() if seen is None else seen
    path = os.path.normpath(path)
    if path in seen or not os.path.isfile(path):
        return []
    seen.add(path)
    out = []
    for line in read(path).splitlines():
        m = INCLUDE_RE.match(line)
        if m:
            out += flatten(_resolve(cfgdir, m[1]), cfgdir, seen)
        else:
            out.append((path, line))
    return out


def detect(cfgdir=CFG):
    """Active CRT config = file of the last custom_shaders line in the flattened kitty.conf."""
    flat = flatten(os.path.join(cfgdir, "kitty.conf"), cfgdir)
    hits = [(f, m[1]) for f, l in flat if (m := SHADER_KEY_RE.match(l))]
    if not hits:
        raise DetectError(f"no custom_shaders in {cfgdir}/kitty.conf include chain")
    conf, name = hits[-1]
    pipeline = os.path.join(cfgdir, "shaders", name + ".pipeline")
    if not os.path.isfile(pipeline):
        raise DetectError(f"missing {pipeline}")
    tokens = [t for l in read(pipeline).splitlines() if (m := re.match(r"\s*shaders\s+(.*)", l))
              for t in m[1].split("#")[0].split()]
    consts = {}
    for t in tokens:
        slang = os.path.join(cfgdir, "shaders", t + ".slang")
        if not os.path.isfile(slang):
            raise DetectError(f"missing {slang}")
        for k, v in parse_consts(read(slang)).items():
            consts.setdefault(k, v)
    if not consts:
        raise DetectError(f"no float/float3 static consts in shaders of {pipeline}")
    return Active(name, conf, pipeline, consts, [l for _, l in flat])


def list_crt_configs(cfgdir):
    """Stems of top-level *.conf (except kitty.conf) with an uncommented custom_shaders line."""
    return sorted(os.path.basename(p)[:-5] for p in glob.glob(os.path.join(cfgdir, "*.conf"))
                  if os.path.basename(p) != "kitty.conf"
                  and any(SHADER_KEY_RE.match(l) for l in read(p).splitlines()))


def switch_include(text, cfgdir, names, selected):
    """Comment out includes of other listed configs, uncomment (or append) the selected one."""
    listed = {_resolve(cfgdir, n + ".conf"): n for n in names}
    out, found = [], False
    for line in text.splitlines():
        m = INCLUDE_ANY_RE.match(line)
        n = m and listed.get(_resolve(cfgdir, m[3]))
        if n == selected:
            line, found = re.sub(r"^(\s*)#\s*", r"\1", line), True
        elif n and not m[2]:
            line = "# " + line
        out.append(line)
    if not found:
        out.append(f"include ./{selected}.conf")
    return "\n".join(out) + "\n"


def srgb_to_linear(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def linear_to_srgb(c):
    c = min(max(c, 0.0), 1.0)
    return c * 12.92 if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055


def hex_to_linear3(h):
    return tuple(srgb_to_linear(int(h[i:i + 2], 16) / 255) for i in (1, 3, 5))


def linear3_to_hex(v):
    return "#" + "".join(f"{round(linear_to_srgb(c) * 255):02x}" for c in v)
```

- [ ] **Step 4: Run, expect pass**

Run: `./kitty-configurator --selftest`
Expected: `7 passed`

- [ ] **Step 5: Smoke-test against the real config (read-only)**

Run: `python3 -c "import runpy; k=runpy.run_path('kitty-configurator'); a=k['detect'](); print(a.name, a.conf, list(a.consts))"`
Expected: `retro-green /home/artur/.config/kitty/retro-green.conf ['CURVATURE', 'MARGIN', 'CORNER_RADIUS', 'PHOSPHOR', ...]`, with `CONTRAST` and `BRIGHTNESS` listed if Task 1 is done.

- [ ] **Step 6: Commit**

```bash
git add kitty-configurator
git commit -m "feat: conf keys, include-chain detection, config switch, sRGB/linear"
```

---

### Task 4: Atomic write, reload, Save-as clone

**Files:**
- Modify: `kitty-configurator` (core section; tests above `if __name__`)

**Interfaces:**
- Consumes: `read`, `conf_set`, `detect`, `Active` (Tasks 2–3)
- Produces:
  - `atomic_write(path, text) -> None` (follows symlinks, keeps mode, new files get 0644)
  - `reload_kitty() -> bool` (False when pkill matched nothing)
  - `NAME_RE`
  - `clone_config(cfgdir, act: Active, new: str) -> str | None` (returns an error message or None; does **not** switch)

- [ ] **Step 1: Add failing tests**

```python
@test
def test_atomic_write():
    with tempfile.TemporaryDirectory() as d:
        real, link = os.path.join(d, "real.conf"), os.path.join(d, "link.conf")
        _tree(d, {"real.conf": "old\n"})
        os.chmod(real, 0o640)
        os.symlink(real, link)
        atomic_write(link, "new\n")
        assert os.path.islink(link) and read(real) == "new\n"
        assert os.stat(real).st_mode & 0o777 == 0o640
        atomic_write(os.path.join(d, "fresh.conf"), "x\n")
        assert os.stat(os.path.join(d, "fresh.conf")).st_mode & 0o777 == 0o644
        assert sorted(os.listdir(d)) == ["fresh.conf", "link.conf", "real.conf"]  # no temp left


@test
def test_clone_config():
    with tempfile.TemporaryDirectory() as d:
        _tree(d, {"kitty.conf": "include ./old.conf\n",
                  "old.conf": "# hdr\ncustom_shaders old\nfont_size 12\n",
                  "shaders/old.pipeline": "var float A = 2\nstartgroup\nshaders s\nendgroup\n",
                  "shaders/s.slang": "static const float A = 1.0f;\n"})
        act = detect(d)
        for bad in ("bad name", "../x", "", "old"):
            assert clone_config(d, act, bad) is not None, bad
        assert clone_config(d, act, "new") is None
        assert read(os.path.join(d, "new.conf")) == "# hdr\ncustom_shaders new\nfont_size 12\n"
        assert read(os.path.join(d, "shaders", "new.pipeline")) == read(act.pipeline)
        assert read(os.path.join(d, "kitty.conf")) == "include ./old.conf\n"  # switching is the caller's job
```

- [ ] **Step 2: Run, expect failure**

Run: `./kitty-configurator --selftest`
Expected: `NameError: name 'atomic_write' is not defined`

- [ ] **Step 3: Implement (append to core)**

```python
NAME_RE = re.compile(r"[A-Za-z0-9_-]+")


def atomic_write(path, text):
    """Temp file in the target's dir + os.replace; follows symlinks, keeps mode."""
    path = os.path.realpath(path)
    mode = os.stat(path).st_mode & 0o7777 if os.path.exists(path) else 0o644
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".kc-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(tmp)
        raise


def reload_kitty():
    """SIGUSR1 every kitty process (reloads config + recompiles shaders). False if none matched."""
    return subprocess.run(["pkill", "-USR1", "-x", "kitty"]).returncode == 0


def clone_config(cfgdir, act, new):
    """Copy active conf -> NEW.conf (custom_shaders NEW) and pipeline -> shaders/NEW.pipeline."""
    if not NAME_RE.fullmatch(new):
        return f"invalid name {new!r}: use letters, digits, _ and -"
    conf = os.path.join(cfgdir, new + ".conf")
    pipe = os.path.join(cfgdir, "shaders", new + ".pipeline")
    if os.path.exists(conf) or os.path.exists(pipe):
        return f"{new} already exists"
    atomic_write(pipe, read(act.pipeline))
    atomic_write(conf, conf_set(read(act.conf), "custom_shaders", new))
    return None
```

- [ ] **Step 4: Run, expect pass**

Run: `./kitty-configurator --selftest`
Expected: `9 passed`

- [ ] **Step 5: Commit**

```bash
git add kitty-configurator
git commit -m "feat: atomic writes, kitty reload, save-as clone"
```

---

### Task 5: Tk UI, wiring, symlink, manual verification

**Files:**
- Modify: `kitty-configurator` (import block; `# === ui ===` section; `if __name__` block; one test)
- Create: `~/local/bin/kitty-configurator` (symlink)

**Interfaces:**
- Consumes: everything from Tasks 2–4
- Produces: `RANGES`, `CONF_COLORS`, `slider_range(name, default) -> (lo, hi, step)`, `class App`, `main()`

- [ ] **Step 1: Add a failing test**

```python
@test
def test_slider_range():
    assert slider_range("NOISE", 0.05) == (0, 0.5, 0.005)
    assert slider_range("UNKNOWN", 3.0) == (0.0, 6.0, 0.03)
    assert slider_range("UNKNOWN", 0.1) == (0.0, 1.0, 0.005)
```

- [ ] **Step 2: Run, expect failure**

Run: `./kitty-configurator --selftest`
Expected: `NameError: name 'slider_range' is not defined`

- [ ] **Step 3: Add the tkinter imports to the import block (after `import tempfile`)**

```python
import tkinter as tk
from tkinter import colorchooser, messagebox, simpledialog, ttk
```

- [ ] **Step 4: Implement the UI directly under `# === ui ===`**

```python
TITLE = "kitty-configurator"
CONF_COLORS = ("foreground", "background", "cursor", "cursor_text_color",
               "selection_foreground", "selection_background")
RANGES = {  # name: (lo, hi, step); others fall back to slider_range()
    "CURVATURE": (0, 1.5, 0.01), "MARGIN": (0, 0.05, 0.001), "CORNER_RADIUS": (0, 100, 1),
    "SATURATION": (0, 1, 0.01), "GLOW_RADIUS": (0, 20, 0.5), "GLOW_STRENGTH": (0, 2, 0.01),
    "AMBIENT": (0, 0.1, 0.001), "SCANLINES": (0, 1, 0.01), "SCAN_PERIOD": (1, 8, 0.5),
    "NOISE": (0, 0.5, 0.005), "FLICKER": (0, 0.2, 0.005), "VIGNETTE": (0, 1.5, 0.01),
    "CONTRAST": (0.5, 2, 0.01), "BRIGHTNESS": (0.2, 2, 0.01),
}


def slider_range(name, default):
    if name in RANGES:
        return RANGES[name]
    hi = max(1.0, 2 * default)
    return 0.0, hi, hi / 200


class App:
    def __init__(self, root):
        self.root, self.snap, self.pending, self.conf_changes, self.body = root, {}, None, {}, None
        top = ttk.Frame(root, padding=6)
        top.pack(fill="x")
        self.choice = tk.StringVar()
        self.combo = ttk.Combobox(top, textvariable=self.choice, state="readonly", width=20)
        self.combo.bind("<<ComboboxSelected>>", lambda _e: self.switch(self.choice.get()))
        self.combo.pack(side="left")
        for text, cmd in (("Save as…", self.save_as), ("Revert", self.revert), ("Defaults", self.defaults)):
            ttk.Button(top, text=text, command=cmd).pack(side="left", padx=2)
        self.status = ttk.Label(top)
        self.status.pack(side="left", padx=8)
        root.protocol("WM_DELETE_WINDOW", self.close)
        self.load()

    # --- building -------------------------------------------------------
    def load(self):
        """(Re)detect the active config and rebuild every control from disk."""
        act = self.act = detect()
        self.vals = current_values(read(act.pipeline), act.consts)
        own = read(act.conf).splitlines()
        self.combo["values"] = list_crt_configs(CFG)
        self.choice.set(act.name)
        if self.body:
            self.body.destroy()
        self.body = ttk.Frame(self.root, padding=6)
        self.body.pack(fill="both", expand=True)

        sliders = ttk.Frame(self.body)
        sliders.pack(fill="x")
        sliders.columnconfigure((0, 1), weight=1)
        fs = conf_get(own, "font_size")
        start = float(fs or conf_get(act.flat, "font_size") or 11)  # effective value if unset here
        self.font_scale = self.slider(sliders, 0, "font_size" + ("" if fs else " (unset)"),
                                      start, (8, 40, 0.5), self.set_font)
        floats = [n for n, (t, _) in act.consts.items() if t == "float"]
        for i, n in enumerate(floats, 1):
            self.slider(sliders, i, n, self.vals[n], slider_range(n, act.consts[n][1]),
                        lambda v, n=n: self.set_const(n, v))

        colors = ttk.Frame(self.body)
        colors.pack(fill="x", pady=(8, 0))
        colors.columnconfigure((0, 1), weight=1)
        rows = [(n, linear3_to_hex(self.vals[n]), lambda h, n=n: self.set_const(n, hex_to_linear3(h)))
                for n, (t, _) in act.consts.items() if t == "float3"]
        rows += [(k, conf_get(own, k), lambda h, k=k: self.set_conf(k, h)) for k in CONF_COLORS]
        for i, row in enumerate(rows):
            self.color_row(colors, i, *row)

    def slider(self, parent, i, label, value, rng, on_change):
        lo, hi, step = rng
        var, last = tk.DoubleVar(value=value), [value]

        def changed(_):
            v = var.get()
            if abs(v - last[0]) >= step / 2:  # ignore Tk's creation-time callback and rounding
                last[0] = v
                on_change(v)

        s = tk.Scale(parent, label=label, from_=min(lo, value), to=max(hi, value), resolution=step,
                     orient="horizontal", variable=var, length=300, command=changed)
        s.grid(row=i // 2, column=i % 2, sticky="ew", padx=4)
        return s

    def color_row(self, parent, i, label, hexval, on_pick):
        row = ttk.Frame(parent)
        row.grid(row=i // 2, column=i % 2, sticky="ew", padx=4, pady=1)
        cur = [hexval if hexval and HEX_RE.fullmatch(hexval) else None]  # e.g. "none" -> no initial
        swatch = tk.Label(row, width=3, relief="sunken", bg=cur[0] or "#808080")
        swatch.pack(side="left")
        btn = ttk.Button(row, text=f"{label}: {hexval or 'unset'}")
        btn.pack(side="left", fill="x", expand=True, padx=4)

        def pick():
            h = colorchooser.askcolor(initialcolor=cur[0], title=label, parent=self.root)[1]
            if h:
                cur[0] = h
                swatch.config(bg=h)
                btn.config(text=f"{label}: {h}")
                on_pick(h)

        btn.config(command=pick)

    # --- changes --------------------------------------------------------
    def set_const(self, name, v):
        self.vals[name] = v
        self.schedule()

    def set_font(self, v):
        self.font_scale.config(label="font_size")
        self.set_conf("font_size", f"{v:g}")

    def set_conf(self, key, value):
        self.conf_changes[key] = value
        self.schedule()

    def schedule(self):
        if self.pending:
            self.root.after_cancel(self.pending)
        self.pending = self.root.after(200, self.flush)

    def flush(self):
        """Apply the pending debounced change now, if any."""
        if self.pending:
            self.root.after_cancel(self.pending)
            self.pending = None
            self.apply()

    def apply(self):
        act = self.act
        try:
            self.write(act.pipeline, rewrite_pipeline(read(act.pipeline), act.consts, self.vals))
            if self.conf_changes:
                text = read(act.conf)
                for k, v in self.conf_changes.items():
                    text = conf_set(text, k, v)
                self.write(act.conf, text)
                self.conf_changes.clear()
        except OSError as e:
            self.status["text"] = f"write failed: {e}"
            return
        self.reload("applied")

    def write(self, path, text):
        """atomic_write, snapshotting the file on first touch for Revert."""
        old = read(path)
        self.snap.setdefault(path, old)
        if text != old:
            atomic_write(path, text)

    def reload(self, msg):
        self.status["text"] = msg if reload_kitty() else f"{msg}; WARNING: no kitty process for SIGUSR1"

    # --- actions --------------------------------------------------------
    def switch(self, name):
        self.flush()
        if name == self.act.name:
            return
        kc = os.path.join(CFG, "kitty.conf")
        try:
            self.write(kc, switch_include(read(kc), CFG, list_crt_configs(CFG), name))
            self.load()
        except (OSError, DetectError) as e:
            self.choice.set(self.act.name)
            messagebox.showerror(TITLE, str(e))
            return
        self.reload(f"switched to {name}")
        if self.act.name != name:
            messagebox.showerror(TITLE, f"Selected '{name}' but active is '{self.act.name}': "
                                        "an include outside kitty.conf wins. Fix includes by hand.")

    def save_as(self):
        new = simpledialog.askstring(TITLE, "New config name:", parent=self.root)
        if not new:
            return
        self.flush()
        try:
            err = clone_config(CFG, self.act, new)
        except OSError as e:
            err = str(e)
        if err:
            messagebox.showerror(TITLE, err)
            return
        self.switch(new)

    def revert(self):
        if self.pending:
            self.root.after_cancel(self.pending)
            self.pending = None
        self.conf_changes.clear()
        try:
            for path, text in self.snap.items():
                atomic_write(path, text)
            self.load()
        except (OSError, DetectError) as e:
            messagebox.showerror(TITLE, str(e))
            return
        self.reload("reverted")

    def defaults(self):
        self.flush()
        self.vals = {n: d for n, (_, d) in self.act.consts.items()}
        self.apply()
        try:
            self.load()
        except (OSError, DetectError) as e:
            messagebox.showerror(TITLE, str(e))

    def close(self):
        self.flush()
        self.root.destroy()


def main():
    root = tk.Tk()
    root.title(TITLE)
    try:
        App(root)
    except (DetectError, OSError) as e:
        root.withdraw()
        messagebox.showerror(TITLE, str(e))
        sys.exit(1)
    root.mainloop()
```

- [ ] **Step 5: Replace the `if __name__` block**

```python
if __name__ == "__main__":
    selftest() if sys.argv[1:] == ["--selftest"] else main()
```

- [ ] **Step 6: Run the selftest, expect pass**

Run: `./kitty-configurator --selftest`
Expected: `10 passed`

- [ ] **Step 7: Snapshot the live files, then check that startup writes nothing**

```bash
mkdir -p ~/.cache/kc-pre && cp -p ~/.config/kitty/{kitty.conf,retro-green.conf} ~/.config/kitty/shaders/retro-green.pipeline ~/.cache/kc-pre/
timeout 3 ./kitty-configurator; echo "exit=$?"
for f in kitty.conf retro-green.conf; do diff ~/.cache/kc-pre/$f ~/.config/kitty/$f; done
diff ~/.cache/kc-pre/retro-green.pipeline ~/.config/kitty/shaders/retro-green.pipeline && echo CLEAN
```

Expected: `exit=124` (the window ran until the timeout, with no traceback and no error dialog), then `CLEAN`. If the diffs aren't empty, the `step/2` guard in `slider()` is broken.

- [ ] **Step 8: Symlink**

```bash
ln -s ~/Scripts/Tk/kitty-configurator/kitty-configurator ~/local/bin/kitty-configurator
command -v kitty-configurator
```

Expected: `/home/artur/local/bin/kitty-configurator`

- [ ] **Step 9: Manual checks (human, in a kitty window)**

| Action | Expected |
|---|---|
| Drag CURVATURE | Bulge changes about 0.2 s after release; `var float CURVATURE = …` appears above `startgroup` in the pipeline |
| Drag NOISE to 0.05 (the default) | The NOISE `var` line disappears |
| Pick PHOSPHOR red | Text turns red; a `var float3 PHOSPHOR = float3(…)` line appears |
| Drag font_size | Font resizes; `font_size N` is appended to `retro-green.conf`; "(unset)" disappears from the label |
| Pick foreground | `foreground #…` is replaced in `retro-green.conf` |
| Defaults | All owned `var` lines are gone and the look is back to the shader defaults; conf unchanged |
| Save as `test-crt`, drag a slider | `test-crt.conf` and `shaders/test-crt.pipeline` exist; `kitty.conf` has `# include ./retro-green.conf` and `include ./test-crt.conf`; the edit lands in `test-crt.pipeline` |
| Switch back to `retro-green` in the dropdown | The includes flip back |
| Revert, then rerun the 3 `diff` commands from Step 7 | `CLEAN` (the `test-crt` files remain, as the spec says) |
| Save as `bad name` | Error dialog; nothing written |

Clean up: `rm ~/.config/kitty/test-crt.conf ~/.config/kitty/shaders/test-crt.pipeline`

- [ ] **Step 10: Commit**

```bash
git add kitty-configurator
git commit -m "feat: Tk UI with debounced live reload, switch, save-as, revert, defaults"
```

---

## Spec coverage

| Spec section | Task |
|---|---|
| One-time shader edit | 1 |
| Detection 1–5, error on no config / missing files / zero consts | 3 (`detect`), 5 (`main` dialog + exit) |
| Write rules: owned vars, formats, before `startgroup` | 2 |
| Write rules: conf keys replace/append, "unset" | 3, 5 |
| Atomic writes | 4 |
| Debounced reload, `pkill` warning | 4, 5 |
| UI top row, sliders + ranges + fallback, colors (sRGB↔linear, hex) | 3, 5 |
| Revert / Defaults / Switch / Save as | 3, 4, 5 |
| `--selftest` coverage list | 2–5 |
| Manual test (slider → live, Revert → clean diff) | 5 Step 9 |
