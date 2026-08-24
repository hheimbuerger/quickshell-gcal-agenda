# calendar-agenda-waybar

A Python script that fetches Google Calendar agenda via `gcalcli` and formats it for display in a Waybar custom module.

## Architecture

- **Script**: `calendar_agenda.py` -- a single-file Python script using only stdlib (no dependencies beyond `gcalcli` on PATH).
- **Invoked via**: waybar runs the script directly via its shebang (`#!/usr/bin/env -S uv run --script`). The waybar exec is `/path/to/calendar-agenda-waybar/calendar_agenda.py status --json --name Alice`. Waybar inherits the Hyprland session environment via uwsm/systemd-run scope, so `uv` is resolvable. `uv` is mise-managed here — the binary is at `~/.local/share/mise/shims/uv` and there is no `~/.local/bin/uv`, so it is that shim directory that has to be on the PATH waybar sees. See the *uv and Waybar's PATH* section in `README.md`.
- **Data source**: `gcalcli agenda --tsv --nodeclined --military "now" "end of day" --details all`
- **Waybar config**: `~/.config/waybar/config.jsonc` -- module `custom/agenda`
- **Waybar styles**: `~/.config/waybar/style.css` -- selectors under `#custom-agenda`

## Waybar integration

### Output format: JSON (--json flag)

The script outputs waybar-compatible JSON when `--json` is passed:

```json
{"text": "...", "tooltip": "...", "class": ["in-meeting", "has-next"]}
```

The waybar module is configured with `"return-type": "json"`. The `class` array contains CSS classes that can be targeted in `style.css`.

### Current CSS classes

| Class | When | Meaning |
|-------|------|---------|
| `in-meeting` | `now` falls within a timed event | Currently in a meeting |
| `has-next` | There is a future timed event today | There is an upcoming meeting |
| `free` | No current or upcoming meetings | Done for the day |

Classes can combine: when in a meeting with another one coming, both `in-meeting` and `has-next` are set. Target the combination in CSS with `#custom-agenda.in-meeting.has-next`.

### Pango markup for inline styling

Waybar renders text through GTK/Pango. Pango supports `<span>` tags with Pango-specific attributes (`foreground`, `weight`, etc.) -- **not CSS attributes**. `<span class="...">` is not valid Pango and causes waybar to silently render nothing.

**The chosen approach**: use Pango markup for inline text styling (e.g., dimming times with `<span foreground='#888888'>`) combined with CSS classes for module-level state styling (e.g., `in-meeting`, `has-next`).

**CRITICAL**: When using Pango markup, all text content must be properly escaped for XML. Use Python's `html.escape()` on any dynamic text (like calendar event titles) to prevent special characters (`&`, `<`, `>`, `"`, `'`) from breaking the parser. Unescaped characters cause waybar to silently fail to render the module.

Example:
```python
from html import escape as html_escape
title = "Learning & Development"
text = f"{html_escape(title)} <span foreground='#888888'>[in 10m]</span>"
```

### Waybar config gotchas

- **No literal newlines in JSON string values.** Waybar's JSONC parser silently rejects modules with line breaks inside string fields. The entire module disappears with no error.
- **Invalid `return-type` values are silent.** Only `"json"` is valid. Anything else (e.g., `"pango"`) causes the module to silently not load.
- **Non-zero exit codes hide the module.** If the script exits non-zero, waybar hides the module entirely with no error message.
- **Waybar environment**: Waybar runs inside a systemd scope started by the uwsm app daemon. It inherits the Hyprland session environment (including `~/.local/bin`), not the minimal `systemctl --user show-environment` defaults. Do not rely on `systemctl --user show-environment` to reflect what waybar actually sees — check `/proc/$(pgrep -x waybar)/environ` instead.
- **ALWAYS restart waybar after config changes**: `omarchy-restart-waybar`. This is required after ANY edit to `~/.config/waybar/config.jsonc` for changes to take effect. CSS changes reload automatically (`reload_style_on_change: true`) but config changes do not.
- **Waybar logs** are not in `journalctl --user -u waybar` (it's started by Hyprland, not systemd). Use `journalctl --user -b | grep waybar` instead, or run `waybar` directly in a terminal to see stderr.

## Script details

### CLI structure

Uses `argparse` with subcommands. Global flags go before the subcommand:

```
calendar_agenda.py [--json] <command>
```

Currently the only command is `next`. Without `--json`, output is plain text.

### Title normalization

Calendar events titled `"Henrik / <name>"` or `"<name> / Henrik"` are rewritten to `"1-on-1 w/ <name>"`. The name `Henrik` is defined as `MY_NAME` at the top of the script.

### Time formatting

All times are relative, formatted as `HH:MMh` (e.g., `01:23h`). This makes it unambiguous that we're showing hours and minutes, not minutes and seconds.

### All-day events

All-day events are filtered out for the `next` command since they don't have meaningful start/end times for "am I in this meeting right now" logic.

## Meeting Window Script

The `open-meeting-window.sh` script opens the next meeting URL in Chromium on a specific monitor.

**Chromium `--class` limitation**: The `--class` flag only works when combined with `--user-data-dir`. We use a persistent profile directory at `~/.config/chromium-meeting-profile` so that login state and cookies persist across meeting windows.

**Hyprland window rules**: Using the new block-based syntax (as of Hyprland's recent versions) in `~/.config/hypr/apps.conf`. The meeting window is configured with class `chromium-meeting` and positioned using expressions like `(monitor_w-window_w-50)` for dynamic placement. See [Hyprland Window Rules](https://wiki.hypr.land/Configuring/Window-Rules/) for the latest syntax.
