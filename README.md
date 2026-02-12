# calendar-agenda-waybar

A Python script that displays your Google Calendar agenda in Waybar, showing current and upcoming meetings with visual state indicators.

## Features

- Shows current meeting with time remaining
- Shows next upcoming meeting with time until start
- CSS classes for styling based on meeting state (`in-meeting`, `has-next`, `starting-soon`, `free`)
- Click to open meeting URL in floating browser window
- Normalizes 1-on-1 meeting titles

## Requirements

- [uv](https://docs.astral.sh/uv/) (will automatically manage Python 3.12+ installation)
- [gcalcli](https://github.com/insanum/gcalcli) configured with your Google Calendar
- Waybar

## Installation

1. Clone this repository:
   ```bash
   git clone <repo-url> /path/to/calendar-agenda-waybar
   ```

2. Ensure `gcalcli` is installed and authenticated:
   ```bash
   gcalcli agenda
   ```

3. Add the custom module to your Waybar config (`~/.config/waybar/config.jsonc`):
   ```jsonc
   {
     "modules-center": ["custom/agenda"],

     "custom/agenda": {
       "format": "{}",
       "exec": "/path/to/calendar_agenda.py --json --name YourName next",
       "return-type": "json",
       "interval": 60,
       "on-click": "/path/to/open-meeting-window.sh --float"
     }
   }
   ```

   **Note**: The script uses a uv shebang and can be run directly. Replace `YourName` with your actual name for 1-on-1 meeting normalization, or omit `--name` entirely to disable this feature.

4. Add styling to `~/.config/waybar/style.css`:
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

5. Restart Waybar:
   ```bash
   killall waybar && waybar &
   ```

## Configuration

Configure behavior via command-line arguments:

- `--name NAME`: Your name for 1-on-1 title normalization (e.g., `--name Alice`). If omitted, 1-on-1 renaming is disabled.
- `--starting-soon-minutes N`: Minutes threshold for "starting soon" state (default: 5)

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

**Tooltip**:
```
Now: Board meeting (ends 16:00)
Next: 1-on-1 w/ Alice [starts 17:15]
```

## Troubleshooting

- **Module not showing**: Check that the script runs manually: `./calendar_agenda.py --json --name YourName next`
- **No output**: Verify `gcalcli agenda` returns events
- **Config changes not applying**: Restart Waybar (config changes require restart, CSS changes auto-reload)
- **Silent failures**: Check waybar logs: `journalctl --user -b | grep waybar`
- **uv not found**: Make sure `uv` is installed and in your PATH. The script uses `#!/usr/bin/env -S uv run --script` shebang.

## License

MIT
