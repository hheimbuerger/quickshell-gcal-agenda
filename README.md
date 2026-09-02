# upnext (de.heimbuerger.upnext)

An Omarchy 4 (Quickshell) bar-widget plugin that shows your Google Calendar
agenda: current/next meeting on the bar, with a right-click popup listing
every event of the day.

The Python side (`calendar_agenda.py`) does all calendar work — fetching via
`gcalcli`, parsing, 1-on-1 title normalization, current/next selection — and
is independently runnable from a terminal. The QML side (`manifest.json`,
`BarWidget.qml`, `Panel.qml`) owns everything visual: layout, theme colors,
the live countdown, and the popup.

See `PLUGIN-SPEC.md` for the full design rationale and requirements.

## Features

- Bar label: current meeting with time remaining, next meeting with time
  until start, colored by state from the active Omarchy theme (never
  hardcoded hex — recolors live on `omarchy theme set`). An upcoming
  meeting's color ramps smoothly from plain to urgent red over its last 30
  minutes; once it starts, it stays urgent red until a meeting window is
  actually detected open, at which point it turns muted/calm — so red
  specifically means "you might be late," not just "the clock hit zero."
- Right-click popup: every event of the day, including ones that already
  ended (so a meeting that's running long stays joinable), color-coded by
  the same proximity model as the bar label, with a one-click join for any
  row that has a conference link.
- Two pinned popup rows not tied to any calendar event: "Start a new
  meeting" (an instant ad-hoc call) and "Open Meet" (the provider's
  overview screen — recent meetings, join by code).
- Left click joins the current/next meeting directly; middle click forces a
  refresh.
- Normalizes 1-on-1 meeting titles (`Bob / Alice` → `1-on-1 w/ Bob`, where
  `Alice` is your own configured name).

## Requirements

- [uv](https://docs.astral.sh/uv/) managed via [mise](https://mise.jdx.dev/) (see note below)
- [gcalcli](https://github.com/insanum/gcalcli) configured with your Google Calendar
- Omarchy 4.x ("Quattro") with its Quickshell-based bar
- Hyprland (for the `open-meeting-window` subcommand)
- Chromium

## Installation

1. Clone this repository somewhere permanent — the checkout itself becomes
   the plugin source, so avoid moving it later without re-symlinking:
   ```bash
   git clone <repo-url> /path/to/upnext
   ```

2. Install `uv` via mise (see [uv and the login-shell PATH](#uv-and-the-login-shell-path)):
   ```bash
   mise use -g uv
   ```

3. Ensure `gcalcli` is installed and authenticated:
   ```bash
   gcalcli agenda
   ```

4. Symlink the repo into Omarchy's plugin directory and enable it:
   ```bash
   ln -s /path/to/upnext ~/.config/omarchy/plugins/de.heimbuerger.upnext
   omarchy-shell shell rescanPlugins
   omarchy plugin enable de.heimbuerger.upnext
   omarchy bar move de.heimbuerger.upnext --section center
   ```

   `Panel.qml` finds `calendar_agenda.py` itself (`Qt.resolvedUrl` against
   its own file location — the same way `BarWidget.qml` finds `Panel.qml`),
   so there's no path to edit no matter where you cloned it in step 1.

   Editing a `.qml` file here does **not** hot-reload on save the way it
   would for a plugin copied directly into `~/.config/omarchy/plugins/`:
   the shell's file watcher (`inotifywait -r` on the plugins dir) doesn't
   follow the symlink into this repo. `omarchy-shell shell rescanPlugins`
   is the documented way to force a reload, but it does not reliably
   apply plugin QML edits — this is a confirmed upstream bug, not a wrong
   command: `shell.qml`'s reload path guards a component-cache clear with
   `typeof Qt.clearComponentCache === "function"`, but that method is
   C++-only and was never exposed to QML, so the guard is always false and
   Qt just hands back the old cached component for the file's (unchanged)
   URL. Filed as
   [basecamp/omarchy#6981](https://github.com/basecamp/omarchy/issues/6981),
   independently reproduced in
   [#8202](https://github.com/basecamp/omarchy/issues/8202) with the same
   conclusion. There's also a related report of the hot-reload path
   causing actual Quickshell crashes
   ([#7362](https://github.com/basecamp/omarchy/issues/7362)) — a further
   reason not to lean on it. After any edit here, use:
   ```bash
   omarchy restart shell
   ```
   which reliably works, and verify behaviorally rather than trusting a
   clean `journalctl` — a stale reload logs nothing wrong either.

5. Set your name for 1-on-1 title matching (`"Alice / <name>"`) — it
   defaults to the placeholder `John Doe`, which matches nothing on
   purpose:
   ```bash
   omarchy bar set de.heimbuerger.upnext name YourName
   ```
   This is a real plugin setting (`manifest.json`'s `barWidget.schema`),
   stored inline on the widget's entry in `~/.config/omarchy/shell.json` —
   not a value to hand-edit in QML.

6. (Optional) Change what hour your "day" starts at — default is 6am, so
   e.g. at 1am you're still considered in the previous day's window (an
   8am event doesn't show until 6am actually arrives, not at midnight):
   ```bash
   omarchy bar set de.heimbuerger.upnext dayStartHour 4
   ```

## Subcommands

| Command | Description |
|---------|-------------|
| `events [--name NAME] [--day-start-hour H]` | Print today's full agenda (past, current, and future events) as JSON. This is what the plugin polls. Always JSON — there's no `--json` flag. |
| `next-meeting-url [--day-start-hour H]` | Print the conference URL of the current or next meeting |
| `open-meeting-window [--url URL \| --new \| --overview] [--day-start-hour H]` | Open a meeting in a floating Chromium window: `--url` for a specific link, `--new` for an instant ad-hoc meeting, `--overview` for the provider's overview screen, or omit all three to use the current/next meeting's URL (falls back to the overview screen). `--new`/`--overview`/`--url` skip the calendar fetch entirely — they don't need it. |

`--day-start-hour` (default `6`, all three subcommands) defines the
day-boundary window `fetch_agenda()` requests from `gcalcli`: `[H:00 today
or yesterday, H:00 the day after that)`, whichever one `now` currently
falls inside.

## The plugin (`manifest.json`, `BarWidget.qml`, `Panel.qml`)

- `Panel.qml` owns the data: it polls `calendar_agenda.py events` every 60s
  via `Quickshell.Io.Process`, keeps the last good payload if a poll fails
  (never blanks the widget), and ticks a countdown independently of the
  poll every 15s.
- `BarWidget.qml` is a thin shell: it reads display state off the loaded
  `Panel.qml` and renders the bar label plus click routing.
- Bar states (`loading`, `error`, `in-meeting`, `starting-soon`, `has-next`,
  `free`) map to theme tokens (`bar.urgent`, `Color.accent`,
  `bar.foreground`/`barForeground`, `Color.muted`) — see `PLUGIN-SPEC.md` §6.
- Vertical bars (left/right, 28px) show a single state-colored calendar
  glyph instead of the text label; the popup works identically in either
  orientation.

## Chromium meeting window

`open-meeting-window` launches Chromium with class `chromium-meeting` using
a persistent profile at `~/.config/chromium-meeting-profile` (`--class`
only works together with `--user-data-dir`, hence the profile). It does
**not** select a monitor or position the window itself — that's entirely
owned by the Hyprland window rule in `~/.config/hypr/windows.lua`
(`float = true`, `pin = true`, `monitor = screens.external`, fixed size,
top-right offset). A script-side dispatch would race that rule and
sometimes lose, which is why it was removed (`PLUGIN-SPEC.md` `AG-20`/`AG-21`).

The `--new`/`--overview` flags exist so the QML side never has to contain a
literal `meet.google.com` URL — the widget asks for an *intent* ("start
something new", "show the overview"), and this script, as the sole owner of
calendar/meeting-provider knowledge, decides what that resolves to. If you
ever swap calendar backends, this file is the only place that should need
to change.

## uv and the login-shell PATH

The script uses a `uv` shebang (`#!/usr/bin/env -S uv run --script`). `uv`
is mise-managed here, with its shim at `~/.local/share/mise/shims/uv` (no
standalone install at `~/.local/bin/uv`). Both places the plugin invokes the
script — `Panel.qml`'s data-fetch `Process` and `bar.run()` for click
actions — run it via `bash -lc`, i.e. a login shell, which is what resolves
the mise shim. This was a real problem for the old Waybar module (which
launched the script directly, with waybar's own restricted PATH) but isn't
one here as long as the invocation stays behind `bash -lc`.

## Troubleshooting

- **Widget not showing**: `omarchy plugin list` should show `de.heimbuerger.upnext` as
  `enabled`. Check `journalctl --user -b | grep -i "de.heimbuerger.upnext\|omarchy-shell"`
  for QML errors.
- **Script errors**: run it manually: `./calendar_agenda.py events --name Alice`
- **No output / empty agenda**: verify `gcalcli agenda` returns events
- **Popup or click action doing nothing**: test the IPC target directly —
  `qs -p /usr/share/omarchy/shell ipc call de.heimbuerger.upnext toggle`
- **QML/Python edits not applying**: don't trust `rescanPlugins` for this —
  it's affected by an upstream stale-component-cache bug (see
  Installation § step 4). Use `omarchy restart shell`.
- **Current meeting shows red instead of muted/blue even though you were in
  it**: expected if the meeting ended early — `meetingWindowOpen` reflects
  whether a `chromium-meeting` window exists *right now*, not whether you
  were ever in the meeting. Close that window (or the meeting just ends)
  before the calendar's scheduled end time, and the widget reads that as
  "not joined" for the remaining minutes, i.e. `in-progress-unjoined` red
  (see Bar/popup color model in `CLAUDE.md`). Not currently distinguished
  from "never joined at all" — a possible future improvement, not a bug.

## License

MIT
