# calendar-agenda-waybar

A Python script that displays your Google Calendar agenda in Waybar, showing current and upcoming meetings with visual state indicators.

## Features

- Shows current meeting with time remaining
- Shows next upcoming meeting with time until start
- Tooltip shows all remaining events of the day (`HH:MM-HH:MM: Title`)
- CSS classes for styling based on meeting state (`in-meeting`, `has-next`, `starting-soon`, `free`)
- Left-click opens next meeting's URL in a floating browser window (falls back to meet.google.com if no meeting)
- Right-click opens meet.google.com for browsing/joining meetings manually
- Normalizes 1-on-1 meeting titles

## Requirements

- [uv](https://docs.astral.sh/uv/) managed via [mise](https://mise.jdx.dev/) (see note below)
- [gcalcli](https://github.com/insanum/gcalcli) configured with your Google Calendar
- Waybar
- Hyprland (for the `open-meeting-window` subcommand)
- Chromium

## Installation

1. Clone this repository:
   ```bash
   git clone <repo-url> /path/to/calendar-agenda-waybar
   ```

2. Install `uv` via mise (important — see [uv and Waybar's PATH](#uv-and-waybars-path)):
   ```bash
   mise use -g uv
   ```

3. Ensure `gcalcli` is installed and authenticated:
   ```bash
   gcalcli agenda
   ```

4. Add the custom module to your Waybar config (`~/.config/waybar/config.jsonc`):
   ```jsonc
   {
     "modules-center": ["custom/agenda"],

     "custom/agenda": {
       "format": "{}",
       "exec": "/path/to/calendar_agenda.py status --json --name YourName",
       "return-type": "json",
       "interval": 60,
       "on-click": "/path/to/calendar_agenda.py open-meeting-window --float",
       "on-click-right": "/path/to/calendar_agenda.py open-meeting-window --float --url https://meet.google.com"
     }
   }
   ```

   **Note**: All invocations use the script's uv shebang directly — no explicit `python3`. Replace `YourName` with your name for 1-on-1 meeting normalization, or omit `--name` entirely to disable it.

5. Add styling to `~/.config/waybar/style.css`:
   ```css
   #custom-agenda {
     padding: 0 10px;
     color: #cdd6f4;
   }

   #custom-agenda.in-meeting {
     background-color: #f38ba8;
     color: #1e1e2e;
   }

   #custom-agenda.has-next {
     background-color: #fab387;
     color: #1e1e2e;
   }

   #custom-agenda.starting-soon {
     background-color: #f9e2af;
     color: #1e1e2e;
   }

   #custom-agenda.free {
     color: #a6e3a1;
   }
   ```

6. Restart Waybar:
   ```bash
   killall waybar && waybar &
   ```

## Configuration

Configure behavior via command-line arguments:

These are arguments to the `status` subcommand:

- `--name NAME`: Your name for 1-on-1 title normalization (e.g., `--name Alice`). If omitted, 1-on-1 renaming is disabled.
- `--starting-soon-minutes N`: Minutes threshold for "starting soon" state (default: 5)

## Subcommands

| Command | Description |
|---------|-------------|
| `status [--json] [--name NAME] [--starting-soon-minutes N]` | Render current/next meeting; `--json` outputs waybar-compatible JSON |
| `next-meeting-url` | Print the conference URL of the current or next meeting |
| `open-meeting-window [--float] [--url URL]` | Open meeting in Chromium; omit `--url` to use the next meeting's URL (falls back to meet.google.com) |

## CSS Classes

| Class | Condition | Meaning |
|-------|-----------|---------|
| `in-meeting` | Currently in a timed event | You're in a meeting right now |
| `has-next` | Upcoming timed event today | You have another meeting coming |
| `starting-soon` | Next meeting starts within 5 minutes | Meeting is about to start |
| `free` | No current or upcoming meetings | Done for the day |

Classes can combine (e.g., `in-meeting` + `has-next`). Target combinations with `#custom-agenda.in-meeting.has-next`.

## Output Format

**Text display** (when in meeting + upcoming):
```
Board meeting [44m remaining] ★ 1-on-1 w/ Alice [in 01:15h]
```

**Tooltip** (all remaining events):
```
14:00 - 15:00: Board meeting
15:30 - 16:00: Sync w/ Bob
17:15 - 18:00: 1-on-1 w/ Alice
```

## Chromium Meeting Window

The `open-meeting-window` subcommand opens a Chromium window with class `chromium-meeting` using a persistent profile at `~/.config/chromium-meeting-profile` (preserves login state). It targets monitors in priority order `DP-1 → DP-2 → eDP-1` and positions the floating window in the top-right corner.

**Hyprland window rules**: Set rules for `class:chromium-meeting` in your Hyprland config (e.g., `~/.config/hypr/apps.conf`) to make the window float automatically.

## uv and Waybar's PATH

The script uses a `uv` shebang (`#!/usr/bin/env -S uv run --script`). Waybar does not inherit your shell's PATH — it gets a minimal PATH set at session startup by the display manager and compositor. If `uv` was installed via the standalone installer (to `~/.local/bin/uv`), it won't be found by Waybar at boot, and the module will silently disappear.

The fix is to install `uv` via [mise](https://mise.jdx.dev/), which puts a shim in `~/.local/share/mise/shims/` — a directory that *is* included in the boot-time PATH on mise-based setups:

```bash
mise use -g uv        # installs uv and creates the shim
rm ~/.local/bin/uv    # remove the standalone install if present
```

After this, `uv` is found at boot, and the module loads correctly without needing a manual Waybar restart. Use `mise upgrade uv` to keep it current (`uv self update` no longer applies).

## Troubleshooting

- **Module not showing**: Check that the script runs manually: `./calendar_agenda.py status --json --name YourName`
- **No output**: Verify `gcalcli agenda` returns events
- **Config changes not applying**: Restart Waybar (config changes require restart, CSS changes auto-reload)
- **Silent failures**: Check waybar logs: `journalctl --user -b | grep waybar`
- **uv not found at boot**: See [uv and Waybar's PATH](#uv-and-waybars-path) above.

## License

MIT
