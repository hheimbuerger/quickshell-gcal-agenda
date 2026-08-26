# Spec — Calendar agenda as an Omarchy bar plugin

Status: **implemented, 2026-08-24.** `manifest.json`, `BarWidget.qml`, `Panel.qml`
and the `calendar_agenda.py` changes below are all in this repo and verified
live against the running `omarchy-shell` (plugin enabled, placed in the bar's
center section, popup opened/closed and a join action exercised via
`qs ipc call de.heimbuerger.agenda ...`, no QML errors). Kept as the design record — the
`AG-n` IDs are referenced from `CLAUDE.md` and code comments.

**Post-implementation update, same day:** `status`/`cmd_status` (Route A, §3)
was deleted outright rather than kept as a fallback — its only justification
was "before the widget exists," which stopped being true once the plugin
worked. References to it below (§3, §5, the acceptance criteria) describe
history, not current behavior; the plugin id also changed from `hh.agenda`
to `de.heimbuerger.agenda` (reverse-domain, per the shell's own manifest
convention) after this doc was written.

This document is the requirements and design brief for replacing the Waybar
`custom/agenda` module with a first-class Omarchy 4 bar-widget plugin. It is
self-contained: everything a coding session needs to start is either here or
linked from §10.

Requirements carry stable IDs (`AG-n`). Refer to them by ID.

---

## 1. Why

Omarchy 4 replaced Waybar with a Quickshell-based bar. The agenda module did
not survive the migration, and the bar currently has no agenda at all.

The obvious port — an inline *command module* that runs the existing script —
technically works but is a downgrade (see §3). More importantly, Waybar was
always the ceiling on this widget: it could only ever render **a text label
with a hover tooltip**. QML lifts that ceiling. This is the moment to build
the thing the tool wanted to be, not to re-create the constraint.

The Python script is good and stays. This is a **presentation-layer rewrite**,
not a logic rewrite.

---

## 2. Scope

### In scope

- A new Omarchy bar-widget plugin rendering current/next meeting state.
- A popup panel listing the day's remaining events.
- A new `events` subcommand on `calendar_agenda.py` emitting the full event
  list as JSON.
- Fixing the connector-name monitor priority in `cmd_open_meeting_window`.
- Deciding and documenting where the plugin repo lives (§8, D-1).

### Out of scope

- Changes to TSV parsing or 1-on-1 normalisation.
- Multi-day / week views. Today only, same as now.
- Writing to the calendar. Read-only, same as now.
- Replacing `omarchy.clock`. This is a separate widget that sits next to it.

### Non-goals

- Configurability for its own sake. This is a personal widget; a setting only
  earns its place if the answer genuinely varies.
- Feature parity with the Waybar version as the target. Parity is the floor
  (§6), not the goal.

---

## 3. What exists today, and what the naive port loses

`calendar_agenda.py status --json` emits Waybar-shaped JSON:

```json
{"text": "...", "tooltip": "...", "class": ["in-meeting", "has-next"]}
```

Omarchy 4's inline command module consumes exactly this shape, so Route A
below is roughly a ten-minute job. It loses two things, and both losses are
the argument for building a real widget.

**Loss 1 — the four states collapse to one boolean.**
`shell/plugins/bar/Bar.qml:1778-1782`:

```js
var klass = data.class || data.alt || ""
outputActive = klass === "active" || (Array.isArray(klass) && klass.indexOf("active") !== -1)
```

Only the literal string `"active"` does anything, and it flips one highlight
colour. `in-meeting`, `has-next`, `starting-soon`, `free` and `error` are all
discarded.

**Loss 2 — the Pango markup degrades.**
`shell/Ui/WidgetButton.qml:75` declares a `Text {}` with no `textFormat`, so
Qt's `AutoText` applies. The script's `<span foreground='#888888'>[44m
remaining]</span>` is *Pango* markup, not Qt rich text — Qt wants
`<font color="#888888">`. The tag is detected as rich text and the unsupported
`foreground` attribute is dropped: the text survives, the grey de-emphasis
does not.

One incidental **win** worth noting: the command module runs `exec` through
`bash -lc`, a login shell. The whole "uv is not on Waybar's PATH" problem
documented in `README.md` simply evaporates, and the mise-shims workaround
stops being load-bearing.

### Three routes, for the record

| Route | What | Verdict |
|---|---|---|
| **A** | Inline `type: "command"` module in `shell.json` | Fallback only. ~10 min, loses both of the above. Worth doing on day one if you want the agenda back before the widget exists. |
| **B** | Inline `type: "qml"` module at `~/.config/omarchy/bar/modules/agenda.qml` | Full colour control, no manifest, no repo, no settings, no popup plumbing. A reasonable spike. |
| **C** | **A real plugin.** ← *this spec* | Manifest-backed, git-installable, hot-reloading, popup-capable. |

Route A config, for the historical record (no longer runnable as-is —
`status` and `--float` were both removed after this doc was written):

```json
{ "id": "agenda", "type": "command",
  "exec": "/path/to/calendar-agenda/calendar_agenda.py status --json --name Alice",
  "interval": 60,
  "onClick": "/path/to/calendar-agenda/calendar_agenda.py open-meeting-window",
  "onRightClick": "/path/to/calendar-agenda/calendar_agenda.py open-meeting-window --url https://meet.google.com" }
```

---

## 4. Architecture

The seam is **data vs presentation**, and it sits at the process boundary.

```
gcalcli ──> calendar_agenda.py ──JSON on stdout──> Widget.qml ──> bar + popup
            (data: fetch, parse,                   (presentation: layout,
             normalise, select)                     colour, timing, input)
```

**The Python side owns** gcalcli invocation, TSV parsing, 1-on-1 title
normalisation, all-day filtering, current/next selection, and the
`chromium-meeting` launch. It stays the single source of calendar truth, and
stays independently runnable from a terminal.

**The QML side owns** everything visual and everything temporal below the poll
interval: layout, colour per state, the countdown tick, urgency animation,
click routing, and the popup.

The interval poll drops to ~60 s purely as a *data* refresh. Today the 60 s
poll is also the clock resolution — a QML `Timer` decouples those (`AG-5`).

---

## 5. Data contract — `calendar_agenda.py events --json`

New subcommand. Additive; `status`, `next-meeting-url` and
`open-meeting-window` keep working unchanged so Route A stays available as a
fallback.

Everything below is already parsed by `parse_agenda()` and then discarded — the
work is emitting it, not obtaining it.

```jsonc
{
  "generated_at": "2026-08-24T14:03:11",   // local, ISO 8601, no tz suffix
  "error": null,                            // string when gcalcli failed, else null
  "now": "2026-08-24T14:03:11",
  "current": "abc123",                      // event id, or null
  "next": "def456",                         // event id, or null
  "events": [
    {
      "id": "abc123",
      "title": "1-on-1 w/ Bob",              // already normalised
      "raw_title": "Bob / Alice",            // pre-normalisation, for the tooltip/debug
      "start": "2026-08-24T14:00:00",
      "end":   "2026-08-24T15:00:00",
      "all_day": false,
      "location": null,
      "calendar": "alice@example.com",
      "conference_uri": "https://meet.google.com/xxx-yyyy-zzz",
      "html_link": "https://www.google.com/calendar/event?eid=..."
    }
  ]
}
```

- **`AG-D1` (MUST)** `events[]` contains every event from **start of day** to
  end of day, ordered by start time, including all-day events with
  `all_day: true` and events that have already ended. The widget filters;
  the script does not pre-filter for presentation. This widens
  `fetch_agenda()`'s gcalcli start bound from `"now"` to `"00:00"` (or
  equivalent) — needed so the popup (`AG-8`) can list and rejoin past
  meetings that are still running long. TSV parsing and normalisation are
  otherwise unchanged.
- **`AG-D2` (MUST)** `start`/`end` are ISO 8601 local datetimes. Do not emit
  the split `start_date`/`start_time` pair — that split is a gcalcli TSV
  artefact and QML's `new Date(...)` wants one string.
- **`AG-D3` (MUST)** `conference_uri` falls back to `hangout_link`, matching
  the existing precedence in `get_next_meeting_url()`. Emit the resolved value.
- **`AG-D4` (MUST)** No Pango markup, no HTML escaping, no `★` separator, no
  `[44m remaining]` strings. Raw data only — formatting is the widget's job,
  and `html.escape()` output would be double-escaped by Qt.
- **`AG-D5` (MUST)** Exit 0 with `"error": "<message>"` and `"events": []` when
  gcalcli fails or times out. A non-zero exit gives the widget nothing to
  render an error state from.
- **`AG-D6` (SHOULD)** `--name` and `--starting-soon-minutes` behave as on
  `status`. `starting-soon` is a *presentation* threshold, so the widget may
  own it instead — see D-3.
- **`AG-D7` (MUST)** When two timed events overlap `now` (e.g. a 15:00–15:30
  and a 15:15–15:45 event both in progress), `current` selects the
  **earliest-started** one, not whichever comes last in list order. The
  existing `status` selection loop has no `break` and keeps overwriting
  `current` on every match, so today it silently picks the last overlap
  instead — confirmed live on 2026-08-24. Fixed when porting this selection
  logic into `events` (and backported to `cmd_status` at the time — moot
  now that `cmd_status` is gone).

---

## 6. Functional requirements

### Bar label

- **`AG-1` (MUST)** Show the current meeting's title with time remaining, and
  the next meeting's title with time until start. When both exist, show both,
  separated the way the current script does (`★`, or a QML equivalent).
- **`AG-2` (MUST)** When there is neither, show a "no more meetings" state.
- **`AG-3` (MUST)** Colour the label by state, from theme tokens — never
  hardcoded hex. The four states from `style.css` map as:

  | State | Condition | Token |
  |---|---|---|
  | upcoming, far out | `now` more than 30 min before start | `Color.foreground` |
  | upcoming, close | within 30 min of start | continuous gradient, `foreground` → `urgent` |
  | `in-meeting`, unjoined | `now` within a timed event, no meeting window detected | `Color.urgent` |
  | `in-meeting`, joined | `now` within a timed event, a `chromium-meeting` window is open | `Color.muted` |
  | `free` | neither | `Color.foreground` |
  | `error` | script failed | `Color.urgent` |

  (Post-implementation, twice over: `in-meeting` was originally spec'd as
  flat `urgent`/red, same as `error` — confusing, since that reads as
  "something's wrong" for a normal state. A first pass moved it to
  `accent`, but that couldn't distinguish "you're late" from "you're
  already in it." The final model replaces the flat states and the old
  `starting-soon` threshold with a continuous time-based gradient, and
  makes `urgent` conditional on whether a meeting window is actually
  detected open — see `CLAUDE.md` § Bar/popup color model.)

  The old palette (`#f38ba8` / `#fab387` / `#f9e2af`) is **not** to be carried
  over; theme tokens follow theme switches automatically, which the CSS never did.
- **`AG-4` (SHOULD)** De-emphasise the bracketed time relative to the title —
  the intent behind the old `<span foreground='#888888'>` — using a second
  `Text` element or a `<font color>` span, not Pango.
- **`AG-5` (SHOULD)** Tick the countdown continuously from a QML `Timer`,
  independent of the data poll. "44m remaining" should not be up to 60 s stale.
- **`AG-6` (MAY)** Animate on transition into `in-meeting` / `starting-soon`.
  `bar.urgent` already carries a 420 ms `ColorAnimation` behaviour.
- **`AG-7` (MUST)** Work in all four bar positions. Vertical bars are 28px wide
  and widgets fall back to compact icon-only forms — decide what the agenda
  shows vertically (likely an icon plus minutes, or nothing but a popup trigger).

### Popup

- **`AG-8` (MUST)** Right click opens a popup listing **every event of the
  day** as per-event rows — past, current, and future, not just remaining
  ones (depends on `AG-D1`'s widened fetch) — and not the `\n`-joined
  tooltip string. Each row shows start–end time and title. Past events stay
  listed and joinable so a meeting that ran long can still be rejoined after
  its scheduled end time.
- **`AG-9` (SHOULD)** Colour-code rows by proximity (past / now / soon /
  later), from theme tokens.
- **`AG-10` (SHOULD)** A join affordance per row that has a `conference_uri`.
  The script already parses `conference_uri` for every event and currently
  throws away all but the next one — this is the single biggest capability
  Waybar could not give you.
- **`AG-10a` (MUST)** A "start a new meeting" affordance in the popup
  (a pinned row above the event list) that opens `https://meet.google.com/new`
  in the meeting window — the instant-meeting endpoint, not the bare
  `meet.google.com` overview screen — for an ad-hoc meeting not tied to any
  calendar event. This is what previously lived on right-click; it moves
  here per `D-2`. A second pinned row, "Open Meet", opens the plain
  `https://meet.google.com` overview screen (recent meetings, join-by-code)
  as a separate affordance.
- **`AG-11` (MAY)** Row action to open the event in Google Calendar via
  `html_link`.
- **`AG-12` (MUST)** Use `bar.requestPopout(owner)` / `bar.releasePopout(owner)`
  so only one bar popup is open at a time, and expose `open()`, `close()`,
  `opened` on the widget root — `Bar.findPanelWidget` requires that shape for
  `omarchy-shell shell toggle` routing.

### Interaction

- **`AG-13` (MUST)** RESOLVED per `D-2`: **left = join current/next meeting
  in the floating Chromium window** (unchanged from today), **right = open
  the popup** (`AG-8`). The old right-click "open meet.google.com" action
  moves into the popup as `AG-10a`; no third binding needed.
- **`AG-14` (SHOULD)** Register an `IpcHandler` target so `omarchy-shell` can
  drive it (`refresh`, `open`, `close`, `toggle`). Follow
  `shell/plugins/panels/clock/BarWidget.qml`.
- **`AG-15` (MUST)** A bar surface exists per monitor, so an IPC call lands on
  one instance only. Use the base class's `broadcast(method)` to relay refresh
  to peers, or every screen but one goes stale.

### Data refresh

- **`AG-16` (MUST)** Poll `calendar_agenda.py events --json` on an interval,
  default 60 s, via `Process` + `StdioCollector` from `Quickshell.Io`. See
  `shell/plugins/panels/weather/Panel.qml:331` for the pattern.
- **`AG-17` (MUST)** Never let a failed or slow poll blank the widget. Keep the
  last good payload and render an error state alongside it.
- **`AG-18` (SHOULD)** Refresh on demand, not only on the timer: on popup open,
  and on IPC `refresh`.
- **`AG-19` (MAY)** Retry with backoff after a failure, as the weather plugin
  does (`forecastRetryTimer`, 2500 ms).

### Housekeeping in the Python script

- **`AG-20` (MUST)** `cmd_open_meeting_window` hardcodes
  `monitor_priority = ["DP-1", "DP-2", "eDP-1"]` — connector names, which are
  exactly the fragility eliminated everywhere else in this setup. Connector
  names re-enumerate when cables are swapped. Replace with `desc:` matching, or
  drop the monitor selection entirely (see `AG-21`). Confirmed 2026-08-24:
  `hyprctl monitors -j` exposes a `description` field that is stable across
  port/cable changes — `"Dell Inc. AW3423DWF HWY92S3"` (external) and
  `"Lenovo Group Limited 0x403A"` (laptop panel) on this machine. Match
  against `description` (substring match, since the string is a full EDID
  name), not `name`.
- **`AG-21` (SHOULD)** Verify whether the script still needs to place the
  window at all. `~/.config/hypr/windows.lua` now owns `chromium-meeting`
  placement: float, pin, external monitor, 1200×800, 50px from the top-right.
  A script that dispatches after the window opens runs *after* the rule and
  wins — that is a known failure mode on this machine. If the rule is doing
  the job, delete the dispatch.
- **`AG-22` (SHOULD)** `README.md`, `CLAUDE.md` and `hyprland-meeting-window.md`
  are all stale: they document `open-meeting-window.sh` (deleted, uncommitted),
  Waybar config, and hyprlang `windowrule {}` blocks that no longer exist in
  Hyprland 0.56. Update or delete as part of this work.

---

## 7. Plugin implementation reference

All paths below are under `/usr/share/omarchy/shell/` unless noted.
**Never edit anything there** — it is package-owned and `omarchy update`
overwrites it. Read freely.

### Manifest

A plugin is **a git repo with `manifest.json` at its root**.

This is the actual shipped `manifest.json` (not a hypothetical example —
no `defaults`/`schema` block, since nothing here earns a user-facing setting
per the non-goals in §2):

```json
{
  "schemaVersion": 1,
  "id": "de.heimbuerger.agenda",
  "name": "Agenda",
  "version": "1.0.0",
  "author": "Henrik Heimbuerger",
  "description": "Current and upcoming meetings, with a day agenda popup",
  "kinds": ["bar-widget"],
  "entryPoints": { "barWidget": "BarWidget.qml" },
  "barWidget": {
    "displayName": "Agenda",
    "description": "Current and upcoming meetings, with a day agenda popup",
    "category": "Time",
    "allowMultiple": false,
    "defaultSection": "center"
  }
}
```

Compare with the shipped `plugins/panels/clock/manifest.json` and
`plugins/panels/weather/manifest.json`. The full schema is enforced in
`services/PluginRegistry.qml`.

### Widget root

Extend the `BarWidget` base from `qs.Ui` (`Ui/BarWidget.qml`). It supplies:

| Member | What |
|---|---|
| `bar` | the host Bar instance, injected |
| `moduleName` | canonical widget id, injected |
| `settings` | the inline `shell.json` layout entry, injected |
| `vertical`, `barSize` | bar geometry, lifted off the host |
| `setting(name, fallback)` | read one value from `settings` |
| `broadcast(method)` | call `method` on every per-monitor instance (`AG-15`) |

The host injects `bar`, `moduleName`, `settings` at load time. `bar` exposes:

- `bar.foreground`, `bar.background`, `bar.urgent` — live-updated theme colours
- `bar.fontFamily` — current monospace family
- `bar.position` (`top`/`bottom`/`left`/`right`), `bar.vertical`, `bar.barSize`
- `bar.run(command)` — fire-and-forget bash exec
- `bar.shellQuote(value)` — safe shell-quote
- `bar.showTooltip(target, text)` / `bar.hideTooltip(target)`
- `bar.requestPopout(owner)` / `bar.releasePopout(owner)`

Richer theme tokens live on the `Color` singleton (`Commons/Color.qml`):
`Color.foreground`, `.background`, `.accent`, `.urgent`, `.muted`, plus
namespaced groups `Color.bar.*`, `Color.popups.*`, `Color.tooltip.*`.
`Commons/Style.qml` carries sizing and state-fill helpers.

### Worked examples to copy from

| Need | Read |
|---|---|
| Label + popup, IPC, settings write-back | `plugins/panels/clock/BarWidget.qml` (+ `Panel.qml`) |
| External data on an interval, retry, error state | `plugins/panels/weather/Panel.qml` |
| Reusable button chrome | `Ui/WidgetButton.qml`, `Ui/BarIconButton.qml` |
| Popup surface | `Ui/PopupCard.qml`, `Ui/Panel.qml`, `Ui/PanelController.qml` |

### Install and iterate

```bash
omarchy-shell shell rescanPlugins      # first-time discovery of a new plugin dir
omarchy plugin enable de.heimbuerger.agenda        # plugins land DISABLED after install
omarchy plugin list                    # ids + enabled state
omarchy bar move de.heimbuerger.agenda --section center
omarchy restart shell                  # use this after every subsequent edit
```

Saving any file under `~/.config/omarchy/plugins/` is *supposed* to reload
plugin code automatically, and initial discovery of a newly-added plugin
directory via `rescanPlugins` does work — but reloading *edited* code
through either path doesn't reliably work right now (confirmed upstream
bug, not specific to this repo — see `D-1`-adjacent note below and
README.md § step 4). Budget for a full `omarchy restart shell` after every
edit rather than expecting the hot-reload loop to just work.

Layout and per-widget settings persist to `~/.config/omarchy/shell.json`, which
hot-reloads on save. Settings are **inline on the layout entry** — no
sub-object, no separate file, no merge layers:

```json
{ "id": "de.heimbuerger.agenda", "intervalSeconds": 60, "startingSoonMinutes": 5 }
```

> **Plugins are unsandboxed QML inside `omarchy-shell`.** That is fine for
> code you wrote; it is the reason `omarchy plugin add` warns before cloning
> and lands plugins disabled.

---

## 8. Decisions to make before writing code

- **`D-1` — where does the plugin live? RESOLVED: symlink, repo stays put.**
  `manifest.json` and the QML land at the root of this repo
  (`/path/to/calendar-agenda-waybar`), which is not renamed for now (that's a
  later, separate cleanup). `~/.config/omarchy/plugins/de.heimbuerger.agenda` is a
  **symlink** into this repo root. Verified against the actual scan code in
  `services/PluginRegistry.qml::rescan()` — third-party plugins are found via
  `for sub in "$dir"/*/; do [[ -f "$sub/manifest.json" ]] ...`, a bash glob
  and `[[ -f ]]` test, both of which follow symlinks. The spec's earlier
  "unverified" note (option 3) was overly cautious; this works — for
  discovery. **Caveat found in practice**: the live-reload watcher
  (`inotifywait -r` on the plugins dir) does *not* follow the symlink, so
  editing a file here doesn't hot-reload the way editing a plugin copied
  directly into `~/.config/omarchy/plugins/` would — and that copied-in
  path doesn't actually reliably hot-reload either: `omarchy-shell shell
  rescanPlugins` is affected by a confirmed upstream stale-component-cache
  bug (`Qt.clearComponentCache` isn't real in QML — see README.md § step 4
  and `basecamp/omarchy#6981`/`#8202`). `omarchy restart shell` after every
  edit is the actual workaround, not `rescanPlugins`.

- **`D-2` — click bindings. RESOLVED: left = join, right = popup.**
  `AG-13`'s original proposal (left = popup) would have broken the existing
  "left-click joins the next meeting" muscle memory; keeping join on left
  avoids that. Right-click now owns the popup. The "open meet.google.com
  fresh" action (previously right-click) moves into the popup itself as a
  "start a new meeting" row — see `AG-10a` — so no third binding is needed.

- **`D-3` — who owns `starting-soon`? RESOLVED: the widget.** Moot now that
  `status`/Route A is gone — `startingSoonMinutes` is a `Panel.qml` property,
  computed from `events` against the live-ticking `lastTick`, not something
  the script emits.

- **`D-4` — one plugin or two?** The per-screen workspaces widget
  (`~/Documents/omarchy/workspaces-bar-widget.md`) is the same skill and the
  same mechanics. One repo with two `bar-widget` entry points is plausible;
  so is keeping them apart. Not urgent — decide when the second one starts.

---

## 9. Acceptance criteria

Done when all of these hold:

1. `calendar_agenda.py events` emits the §5 shape (always JSON — there's no
   `--json` flag, unlike the old `status`), validates as JSON, and exits 0
   even when gcalcli is unavailable.
2. ~~`calendar_agenda.py status --json` still works unchanged (Route A
   remains a live fallback).~~ Superseded: `status`/Route A was deleted
   outright (see the update note at the top of this doc) rather than kept.
3. `omarchy plugin list` shows `de.heimbuerger.agenda`, and enabling it puts the widget in
   the bar's center section.
4. All five states (`in-meeting`, `starting-soon`, `has-next`, `free`, `error`)
   are visually distinct, and every colour comes from a theme token.
5. Switching themes with `omarchy theme set <name>` recolours the widget with
   no restart and no hardcoded hex left in the QML.
6. The countdown advances between data polls.
7. Right click opens a popup with one row per event of the day (past and
   future); a row with a conference URI can be joined from the popup, and a
   "start a new meeting" row is present.
8. The widget renders correctly on both monitors simultaneously, and an IPC
   `refresh` updates both.
9. `AG-20` is fixed: no connector names left in `calendar_agenda.py`.
10. `README.md` / `CLAUDE.md` describe the plugin, not Waybar.

---

## 10. Reference index

| What | Where |
|---|---|
| Plugin manifest schema, IPC contract, `shell.json` shape | `/usr/share/omarchy/shell/README.md` |
| Bar widget catalogue, custom modules, `bar.*` properties | `/usr/share/omarchy/shell/plugins/bar/README.md` |
| First-party plugin table | `/usr/share/omarchy/shell/plugins/README.md` |
| Manifest validation | `/usr/share/omarchy/shell/services/PluginRegistry.qml` |
| Command-module class collapse | `/usr/share/omarchy/shell/plugins/bar/Bar.qml:1769-1788` |
| Missing `textFormat` | `/usr/share/omarchy/shell/Ui/WidgetButton.qml:75` |
| Upgrade context, `BAR-1`…`BAR-3` inventory rows | `~/Documents/omarchy/QUATTRO-UPGRADE.md` (§8 and Appendix A) |
| Sibling project: per-screen workspaces widget | `~/Documents/omarchy/workspaces-bar-widget.md` |
| `chromium-meeting` window rules (current, Lua) | `~/.config/hypr/windows.lua` |
| Machine-specific Omarchy notes | `~/.claude/skills/omarchy-local/SKILL.md` |
| Omarchy v4 syntax and commands | `~/.claude/skills/omarchy/` (symlink to the shipped skill) |

### Verified against

Omarchy 4.0.0-1, Hyprland 0.56.2, 2026-08-24. Every source claim in §3 and §7
was read from the installed tree, not recalled. The implementation itself was
exercised live against the same running `omarchy-shell` — see the Status
line at the top of this document.
