# calendar-agenda (de.heimbuerger.agenda)

An Omarchy 4 (Quickshell) bar-widget plugin. `calendar_agenda.py` fetches
and parses the Google Calendar agenda via `gcalcli`; `manifest.json` +
`BarWidget.qml` + `Panel.qml` render it on the bar and in a day-agenda
popup. This directory *is* the plugin source — it's symlinked from
`~/.config/omarchy/plugins/de.heimbuerger.agenda` (see README.md § Installation), not
copied there.

See `PLUGIN-SPEC.md` for the full requirements/design doc this was built
from (`AG-n` IDs referenced below trace back to it).

## Architecture

- **Data (`calendar_agenda.py`)**: single-file, stdlib-only Python (no deps
  beyond `gcalcli` on PATH). Fetches the whole "day" window from `gcalcli`
  (not just from `now` — the popup needs to show already-ended meetings,
  `AG-D1`), parses, normalizes 1-on-1 titles, and picks current/next.
  Independently runnable from a terminal.
- **Day boundary**: a "day" is `[dayStartHour:00, dayStartHour:00 next
  calendar day)` — `day_bounds()` picks whichever such window `now` falls
  in, default `dayStartHour=6`, not midnight-to-midnight. So at 1am you're
  still in yesterday's window; an 8am event doesn't appear until 6am
  actually arrives. Configurable per `--day-start-hour` (script) /
  `dayStartHour` (plugin setting, see README.md).
- **gcalcli is the expensive part.** `fetch_agenda()`'s network round-trip
  measured ~1s (vs. ~80ms for `uv`/Python startup) — that's the real cost
  of any code path that calls it, not `uv` or Python. Two things route
  around this: `open-meeting-window --new`/`--overview`/`--url` skip
  `fetch_agenda()` in `main()` entirely (they don't need calendar data),
  and `Panel.qml`'s `joinCurrentOrNext()` joins `currentEvent`/`nextEvent`'s
  already-polled `conference_uri` directly via `--url` instead of shelling
  out to the argument-less `open-meeting-window`, which would otherwise
  redo the fetch just to re-derive a URL already sitting in memory. Falls
  back to the argument-less path only when the cached event has no
  `conference_uri`. Don't reintroduce an unconditional fetch on the click
  path — that's the latency this was built to avoid.
- **Presentation (QML)**: `Panel.qml` polls `calendar_agenda.py events
  --name <configured name>` every 60s via `Quickshell.Io.Process` and owns all display
  state (colors, countdown, popup). `BarWidget.qml` is a thin shell that
  reads that state and renders the bar label + click routing. This split
  (data process emits raw JSON; QML does all formatting/coloring) is
  deliberate — see `PLUGIN-SPEC.md` §4.
- **Invocation**: both the `Process` in `Panel.qml` and `bar.run()` (used
  for click actions) run the script via `bash -lc`, i.e. a login shell —
  needed because `uv` is mise-managed (shim at
  `~/.local/share/mise/shims/uv`, no `~/.local/bin/uv`) and Quickshell's own
  process environment doesn't reliably carry that shim directory on PATH.
  Do not invoke the script as a bare argv (`Process { command: [scriptPath, ...] }`)
  without the `bash -lc` wrapper — that reintroduces the exact PATH problem
  the old Waybar module had.
- **Finding the script**: `Panel.qml`'s `scriptPath` is *not* a hardcoded
  absolute string — it's `urlToPath(Qt.resolvedUrl("calendar_agenda.py"))`,
  the same relative-to-this-file resolution `BarWidget.qml` already uses to
  find `Panel.qml`. This works no matter where the plugin is cloned or
  symlinked from, so nobody installing this plugin has to hand-edit a path
  in QML. Don't regress this back to a literal path string.

## The `events` JSON contract

`calendar_agenda.py events --name <configured name>` is what the plugin consumes.
Shape (see `PLUGIN-SPEC.md` §5 for the full spec):

```jsonc
{
  "generated_at": "...", "error": null, "now": "...",
  "current": "<event id or null>", "next": "<event id or null>",
  "events": [ { "id", "title", "raw_title", "start", "end", "all_day",
                "location", "calendar", "conference_uri", "html_link" } ]
}
```

- `events[]` covers the whole day (start-of-day to end-of-day), including
  past and all-day events — the widget/popup filters, the script doesn't.
- `error` is a string (with `events: []`) when `gcalcli` fails; the script
  always exits 0 so a bad payload never hides the widget (`AG-D5`).
- `current`/`next` only ever reference timed (non-all-day) events, and
  `current` picks the **earliest-started** event among overlaps — the
  selection loop only assigns `current` once (first match wins), which is
  what makes this correct given gcalcli's output is start-time ascending
  (`AG-D7` — a confirmed bug in the original selection logic, fixed here).
- `conference_uri` is pre-resolved with the `hangout_link` fallback already
  applied (`AG-D3`) — don't re-apply that fallback in QML.

There is no `status` command and no `--json` flag on `events` — `events`
is always JSON, unconditionally. An earlier version had a `status` command
emitting Waybar-shaped `{"text", "tooltip", "class"}` output (`PLUGIN-SPEC.md`
§3, "Route A"), kept initially as a fallback in case the plugin didn't pan
out. It was deleted once the plugin actually worked, since "before the
widget exists" was its only real justification.

## Title normalization

Events titled `"<other> / Alice"` or `"Alice / <other>"` are rewritten to
`"1-on-1 w/ <other>"`, where `Alice` is the `--name` value. This is driven
by the `--name` CLI flag
(`build_one_on_one_pattern`), not a hardcoded constant — every subcommand
that touches titles takes `--name` explicitly.

## Chromium meeting window

`open-meeting-window [--url URL | --new | --overview]` launches Chromium
(`--user-data-dir=~/.config/chromium-meeting-profile --class=chromium-meeting`)
with, in order: the given `--url`, `MEET_NEW_MEETING_URL` for `--new`,
`MEET_OVERVIEW_URL` for `--overview`, or the current/next meeting's
`conference_uri` falling back to `MEET_OVERVIEW_URL` if none of those flags
are given. It does **not** pick a monitor or position the window —
`~/.config/hypr/windows.lua`'s `chromium-meeting` rule owns all of that
(float, pin, external monitor, size, position). A prior version of this
script raced that rule with its own workspace/monitor dispatch and
sometimes lost; that logic was removed entirely rather than patched
(`AG-20`, `AG-21`) — don't reintroduce per-monitor dispatch here.

**QML never contains a literal meeting-provider URL.** `--new`/`--overview`
exist specifically so `Panel.qml` can ask for an intent instead of knowing
what `meet.google.com/new` is — this script is the sole owner of that
knowledge, matching the same "Python owns calendar truth" boundary as
everything else in this file. If you add another QML action that needs a
fixed URL, add a flag here rather than hardcoding the URL in QML.

## Bar/popup color model

`Panel.qml` colors current/next/agenda-row text from a small state machine,
all in `colorForKind`/`upcomingColor`/`inMeetingColor`/`proximityColor` —
deliberately built around only the four theme tokens that actually exist
(`foreground`, `accent`, `urgent`, `muted` — see `Commons/Color.qml`, there's
no dedicated "success"/"active" token):

- **Not yet started**, more than `gradientWindowMinutes` (30) out: plain
  `barForeground`.
- **Not yet started**, inside that window: a continuous `lerpColor` ramp
  from `barForeground` to `urgent`, *not* a threshold flip — this replaced
  an earlier hard "starting-soon" cutoff (5 min, flips straight to a fixed
  color) specifically because a sudden color jump reads worse than a
  gradual one.
- **In progress, not joined**: solid `urgent` — the gradient's natural
  endpoint at zero-minutes-until-start. This is deliberately alarming: the
  event has started and you have no evidence you're in it, so "you might be
  late" is the correct message.
- **In progress, joined** (`meetingWindowOpen` — see below): `Color.muted`
  — deliberately the *least* attention-grabbing tone, matching the "free"
  philosophy below: once you're actually in the meeting there's nothing
  left to act on.
- **Error**: solid `urgent`, unconditionally (overrides everything else —
  see `stateColor`'s priority order).

`urgent` is reused for both "error" and "in-progress-unjoined" on purpose —
both mean "you should look at this now." What it must *not* be reused for
is plain "you're in a meeting" with no further signal, which is what this
model replaced (see the git history around 2026-08-25 if you need the
before/after reasoning) — that read as an alarm for a normal state.

**`meetingWindowOpen`**: a `Timer`+`Process` in `Panel.qml` polls (every
`meetingWindowPollSeconds`, 10s) whether a `chromium-meeting`-classed window
currently exists, via `hyprctl clients -j | jq -e 'any(.[]; .class==...)'`.
This is a window-manager fact, not calendar data, so it's polled directly
here rather than routed through `calendar_agenda.py` (which stays scoped to
calendar truth). It's a deliberately simple proxy for "are you in the
meeting" — window existence, not tab URL or any per-event click tracking —
chosen specifically because it also catches joining a meeting any other way
(the popup's own agenda rows, the pinned "Open Meet" row), not just a join
click this widget itself triggered. It does not disambiguate *which*
calendar event you're in if there are overlapping meetings; that's an
accepted approximation, not a gap to fix.

## QML notes for future changes

- `Panel.qml` never lets a failed/malformed poll overwrite `eventsData` —
  only a payload with `error: null` replaces it; a script-reported error
  just sets `fetchError` so stale current/next info stays on screen
  (`AG-17`). Don't simplify this to "always assign the parsed payload."
- Any `Text` rendering a calendar-derived string (title, time range) must
  set `textFormat: Text.PlainText`. Qt's default `AutoText` will
  autodetect and mangle a title that happens to contain something
  tag-like (e.g. `<Standup>`) — this is the QML analog of the Pango
  `html.escape()` requirement the old Waybar module had.
- Vertical bars (28px) show a single state-colored calendar glyph instead
  of the text label (`AG-7`) — there's no vertical multi-line text layout
  here the way `omarchy.clock` has one.
- **`omarchy-shell shell rescanPlugins` does not reliably apply plugin QML
  edits — this is a confirmed upstream bug, not a wrong command.**
  `shell.qml`'s `finishPluginReload()` guards a cache-clear with
  `if (typeof Qt.clearComponentCache === "function")` — but
  `Qt.clearComponentCache` is a C++-only `QQmlEngine` method never exposed
  to QML's `Qt` object, so `typeof` is always `"undefined"` and the clear
  silently never runs. `Qt.createComponent(url)` then hands back Qt's
  URL-keyed (not mtime-invalidated) cached component for an unchanged file
  path, so `rescanPlugins` re-registers stale bytecode even though it walks
  the plugin directories again. Filed upstream as
  [basecamp/omarchy#6981](https://github.com/basecamp/omarchy/issues/6981),
  independently reproduced in
  [#8202](https://github.com/basecamp/omarchy/issues/8202) (same root
  cause, same conclusion: only `omarchy restart shell` picks up the
  change). See also
  [#7362](https://github.com/basecamp/omarchy/issues/7362) — repeated
  hot-reload attempts have reportedly caused actual Quickshell heap
  corruption/crashes, a further reason to prefer a clean restart over
  leaning on `rescanPlugins` during development, not just a staleness
  concern. Confirmed directly against this plugin too: a newly-added
  `Timer` silently never fired under `rescanPlugins` (no error anywhere in
  `journalctl`), while a *file-write debug probe* proved it fired
  immediately after `omarchy restart shell`. After any plugin QML edit, use
  a full restart and verify behaviorally (don't trust a clean journal as
  proof).
