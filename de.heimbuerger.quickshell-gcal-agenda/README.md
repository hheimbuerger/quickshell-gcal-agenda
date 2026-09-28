# de.heimbuerger.quickshell-gcal-agenda (the Quickshell plugin)

An Omarchy 4 (Quickshell) bar-widget plugin that shows your Google Calendar
agenda: current/next meeting on the bar, with a right-click popup listing
every event of the day. See the [repo root README](../README.md) for how
this fits alongside the `gcal-agenda-cli/` tooling.

The [`gcal-agenda-cli/`](../gcal-agenda-cli/) sibling project does all
calendar work — fetching events directly via the Google Calendar API,
current/next selection, writing Gemini meeting notes — and is independently
runnable from a terminal. The QML side here (`manifest.json`,
`BarWidget.qml`, `Panel.qml`) owns everything visual *and* presentation
formatting: layout, theme colors, the live countdown, the popup, and 1-on-1
title normalization.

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
- Day navigation: arrows either side of the popup's day label step to the
  previous/next business day by default (`skipWeekends`, calendar days if
  turned off); clicking the label itself jumps back to today. Whichever day
  you left it on stays remembered while the bar is running — except "today"
  itself, which always tracks the real current day rather than getting
  stuck on whatever date today happened to be when you last looked.
- Two pinned popup rows not tied to any calendar event: "Start a new
  meeting" (an instant ad-hoc call) and "Open Meet" (the provider's
  overview screen — recent meetings, join by code).
- Left click joins the current/next meeting directly; middle click forces a
  refresh.
- Normalizes 1-on-1 meeting titles (`Bob / Alice` → `1-on-1 w/ Bob`, where
  `Alice` is your own configured name).

## Requirements

- [uv](https://docs.astral.sh/uv/) managed via [mise](https://mise.jdx.dev/) (see note below)
- [`gcal-agenda-cli/`](../gcal-agenda-cli/) set up and authorized (see its own README) — this plugin shells out to it for all calendar data
- Omarchy 4.x ("Quattro") with its Quickshell-based bar
- Hyprland (for the default meeting-launch script's window rule)
- Chromium (or whatever your own meeting-launch script uses instead)

## Installation

1. Clone this repository somewhere permanent — its `de.heimbuerger.quickshell-gcal-agenda/`
   subdirectory becomes the plugin source, so avoid moving the checkout
   later without re-symlinking:
   ```bash
   git clone <repo-url> /path/to/quickshell-gcal-agenda
   ```

2. Install `uv` via mise (see [uv and the login-shell PATH](#uv-and-the-login-shell-path)):
   ```bash
   mise use -g uv
   ```

3. Set up and authorize `gcal-agenda-cli/` (its own README covers the
   Google Cloud Console setup and OAuth flow), then confirm it works:
   ```bash
   cd ../gcal-agenda-cli && uv run cli.py events
   ```

4. Symlink this subdirectory into Omarchy's plugin directory and enable it:
   ```bash
   ln -s /path/to/quickshell-gcal-agenda/de.heimbuerger.quickshell-gcal-agenda ~/.config/omarchy/plugins/de.heimbuerger.quickshell-gcal-agenda
   omarchy-shell shell rescanPlugins
   omarchy plugin enable de.heimbuerger.quickshell-gcal-agenda
   omarchy bar move de.heimbuerger.quickshell-gcal-agenda --section center
   ```

   `Panel.qml` finds `gcal-agenda-cli/` and the default launch script itself
   (`Qt.resolvedUrl` against its own file location, resolved through
   `realpath` to survive the symlink — the same self-locating mechanism
   `BarWidget.qml` uses to find `Panel.qml`), so there's no path to edit no
   matter where you cloned it in step 1.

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
   omarchy bar set de.heimbuerger.quickshell-gcal-agenda name YourName
   ```
   This is a real plugin setting (`manifest.json`'s `barWidget.schema`),
   stored inline on the widget's entry in `~/.config/omarchy/shell.json` —
   not a value to hand-edit in QML.

6. (Optional) Change what hour your "day" starts at — default is `0`
   (plain midnight, ordinary local-time behavior). Set it higher if you
   mentally treat the hours right after midnight as still "yesterday" (as
   in "let's sleep in tomorrow" said at 2am, meaning a few hours from now,
   not the next calendar date). This isn't just a fetch-window tweak — it
   shifts what the popup itself calls "today": with `dayStartHour 6`, at
   2am the popup still shows yesterday's date as "Today" and an 8am event
   later that morning doesn't show up until 6am actually arrives; the
   arrow-nav and "Today"/"Yesterday"/"Tomorrow" labels shift the same way,
   so everything stays consistent. Leave it at `0` for plain calendar-day
   behavior:
   ```bash
   omarchy bar set de.heimbuerger.quickshell-gcal-agenda dayStartHour 6
   ```

7. (Optional) Point at your own meeting-launch script instead of the
   bundled Chromium one — see Chromium meeting window below:
   ```bash
   omarchy bar set de.heimbuerger.quickshell-gcal-agenda meetingLaunchScript /path/to/your/script.sh
   ```

8. (Optional) Day navigation skips weekends by default — each arrow click
   steps to the next/previous business day rather than the next calendar
   day. To step through weekends too instead:
   ```bash
   omarchy bar set de.heimbuerger.quickshell-gcal-agenda skipWeekends false --json
   ```

## The data source (`gcal-agenda-cli/`)

`Panel.qml` polls `uv run cli.py events --json --day-start-hour H` in
`gcal-agenda-cli/` every 60s for today's agenda, current/next event ids, and
the pinned rows' target URLs — this poll always targets today regardless of
which day is browsed in the popup, since it's what drives the bar label's
own current/next display. Browsing to a different day in the popup runs a
separate, one-off `--date <day>` call (never cached — see
`../docs/adr/0002-no-cache-for-browsed-days.md`). See `gcal-agenda-cli`'s
own README for the full JSON contract and its `--meeting-code` option,
which is for manual/terminal use, not something this plugin needs.

## The plugin (`manifest.json`, `BarWidget.qml`, `Panel.qml`)

- `Panel.qml` owns the data: it polls `gcal-agenda-cli` every 60s via
  `Quickshell.Io.Process`, keeps the last good payload if a poll fails
  (never blanks the widget), ticks a countdown independently of the poll
  every 15s, and normalizes 1-on-1 meeting titles (`Bob / Alice` →
  `1-on-1 w/ Bob`) — the CLI only ever returns raw Calendar titles.
- `BarWidget.qml` is a thin shell: it reads display state off the loaded
  `Panel.qml` and renders the bar label plus click routing.
- Bar states (`loading`, `error`, `in-meeting`, `has-next`, `free`) map to
  theme tokens (`bar.urgent`, `Color.accent`, `bar.foreground`/
  `barForeground`, `Color.muted`) — see `PLUGIN-SPEC.md` § Bar/popup color
  model.
- Vertical bars (left/right, 28px) show a single state-colored calendar
  glyph instead of the text label; the popup works identically in either
  orientation.

## Chromium meeting window

Joining a meeting, starting a new one, or opening the overview screen all
resolve to a URL entirely client-side (from the last poll's `conference_uri`,
`meeting_new_url`, or `meeting_overview_url`), then hand that URL to a
launch script — `launchScript` in `Panel.qml`, which is `meetingLaunchScript`
if you've set that, otherwise the bundled
[`open-meeting-chromium.sh`](open-meeting-chromium.sh). Deliberately a
plain shell script rather than plugin code: how a meeting should actually
open (browser, profile, window class, monitor placement) is
personal/system-specific, not something the plugin should have a fixed
opinion on beyond a working default.

The bundled script launches Chromium with class `chromium-meeting` using a
persistent profile at `~/.config/chromium-meeting-profile` (`--class` only
works together with `--user-data-dir`, hence the profile). It does **not**
select a monitor or position the window itself — that's entirely owned by
the Hyprland window rule in `~/.config/hypr/windows.lua` (`float = true`,
`pin = true`, `monitor = screens.external`, fixed size, top-right offset).
A script-side dispatch would race that rule and sometimes lose, which is
why it isn't one (`PLUGIN-SPEC.md` § Chromium meeting window). Write your own
script (any executable taking a URL as `$1`) and point
`meetingLaunchScript` at it to use a different browser, profile, or
placement entirely.

## uv and the login-shell PATH

`uv` is mise-managed here, with its shim at `~/.local/share/mise/shims/uv`
(no standalone install at `~/.local/bin/uv`). Every place the plugin
invokes `gcal-agenda-cli` — `Panel.qml`'s data-fetch `Process` — runs it via
`bash -lc`, i.e. a login shell, which is what resolves the mise shim. This
was a real problem for the old Waybar module (which launched scripts
directly, with waybar's own restricted PATH) but isn't one here as long as
the invocation stays behind `bash -lc`. The meeting-launch script doesn't
need `uv` at all, but is invoked the same way for consistency.

## Troubleshooting

- **Widget not showing**: `omarchy plugin list` should show `de.heimbuerger.quickshell-gcal-agenda` as
  `enabled`. Check `journalctl --user -b | grep -i "de.heimbuerger.quickshell-gcal-agenda\|omarchy-shell"`
  for QML errors.
- **No output / empty agenda**: run `gcal-agenda-cli` manually — `cd ../gcal-agenda-cli && uv run cli.py events --json`
- **Popup or click action doing nothing**: test the IPC target directly —
  `qs -p /usr/share/omarchy/shell ipc call de.heimbuerger.quickshell-gcal-agenda toggle`
- **QML/Python edits not applying**: don't trust `rescanPlugins` for this —
  it's affected by an upstream stale-component-cache bug (see
  Installation § step 4). Use `omarchy restart shell`.
- **Current meeting shows red instead of muted/blue even though you were in
  it**: expected if the meeting ended early — `meetingWindowOpen` reflects
  whether a `chromium-meeting` window exists *right now*, not whether you
  were ever in the meeting. Close that window (or the meeting just ends)
  before the calendar's scheduled end time, and the widget reads that as
  "not joined" for the remaining minutes, i.e. `in-progress-unjoined` red
  (see `PLUGIN-SPEC.md` § Bar/popup color model). Not currently distinguished
  from "never joined at all" — a possible future improvement, not a bug.

## License

MIT
