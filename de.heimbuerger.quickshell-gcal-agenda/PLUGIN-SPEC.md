# Spec — the quickshell-gcal-agenda bar plugin

An Omarchy 4 (Quickshell) bar-widget plugin: current/next meeting on the bar, a day-agenda popup with day navigation, one-click meeting join. `gcal-agenda-cli/` (see its own `CLI-SPEC.md`) is the data source; everything here is presentation — layout, color, timing, input, and the popup.

Requirements carry stable `AG-n` IDs, referenced from code comments; keep them when editing this document. IDs `AG-20`–`AG-22` are retired (they described a since-deleted `gcalcli`-era script) — do not reuse those numbers.

## Scope

- Bar label: current/next meeting state.
- Popup: every event of a browsable day (see Day navigation), with join affordances and two pinned, event-agnostic quick actions.
- Out of scope: writing to the calendar (read-only); this widget only renders what `gcal-agenda-cli` already computes.
- Non-goal: configurability for its own sake — this is a personal widget; a setting earns its place only if the answer genuinely varies (`name`, `dayStartHour`, `meetingLaunchScript`, `skipWeekends` all do).

## Architecture

The seam is **data vs. presentation**, at the process boundary: `gcal-agenda-cli` (a separate `uv` project, independently runnable from a terminal — see its `CLI-SPEC.md`) owns Calendar/Docs API access, current/next selection, and meeting-notes writing; it emits raw, unformatted JSON and takes no name/theme/display settings of its own. This plugin owns everything visual and everything temporal below the poll interval: colors, the countdown, day navigation, title rewriting, and the popup.

`Panel.qml` is the data owner and popup: it polls `gcal-agenda-cli` (`agendaProc`, `AG-16`) and holds `eventsData`/`browsedEventsData`. `BarWidget.qml` is a thin shell that reads `Panel.qml`'s state and renders the bar label plus click routing — it holds no calendar data of its own.

`gcal-agenda-cli` is a sibling directory reached via `Qt.resolvedUrl("..")`-relative resolution, not a hardcoded path — see `README.md` § Installation for why the actual `cd` needs `realpath` (this plugin directory is itself reached through a symlink) and § uv and the login-shell PATH for why the fetch runs via `bash -lc`. Both are established gotchas with their own dedicated README sections; this spec states the design, that README states the traps.

## Settings (`manifest.json`)

| Key | Type | Default | Purpose |
|---|---|---|---|
| `name` | string | `"John Doe"` | 1-on-1 title matching (see Title normalization) — an obvious placeholder default so an unconfigured install is easy to notice (matching just never fires) rather than silently matching the wrong name. |
| `dayStartHour` | integer | `0` | Where a "day" starts (see `CLI-SPEC.md` § Day window and Day navigation `AG-31` below) — configurable because "day" boundary preference genuinely varies by person. Defaults to `0` (plain midnight, no shift) since a non-zero value changes the day-nav label and arrow-stepping too, not just the fetch window, and that's unintuitive for anyone who doesn't already think of early-morning hours as "still yesterday". |
| `meetingLaunchScript` | string | `""` (bundled default) | Path to a custom meeting-launch script (see Chromium meeting window). |
| `skipWeekends` | boolean | `true` | Arrow-stepping in the day-nav popup skips weekend destinations (see Day navigation, `AG-29`). |
| `devFakeNoteEvents` | boolean | `false` | Appends three synthetic notes-bearing events (fixtures in `dev-fixtures/`) so the hover sidebar can be worked on without a real notes-bearing appointment. A development switch, off for normal use — see the repo root's `CLAUDE.md` for how to drive it. |

Settings are read via the base `Panel.setting(name, fallback)` helper and live inline on the widget's `shell.json` layout entry — see `README.md` § Installation for the `omarchy bar set` commands.

## Bar label

- **`AG-1` (MUST)** Show the current meeting's title with time remaining, and the next meeting's title with time until start; show both when both exist.
- **`AG-2` (MUST)** When there is neither, show a "no more meetings" state.
- **`AG-3` (MUST)** Color the label by state, from theme tokens only (`Color.foreground`/`.accent`/`.urgent`/`.muted` — see Bar/popup color model), never hardcoded hex, so the widget recolors on `omarchy theme set` with no restart.
- **`AG-4`** De-emphasize the bracketed time relative to the title (a second `Text` element).
- **`AG-5` (MUST)** Tick the countdown from a QML `Timer` independent of the 60s data poll, so "44m remaining" doesn't sit stale between polls.
- **`AG-7` (MUST)** Work in all four bar positions. Vertical bars (28px) show a single state-colored calendar glyph instead of the text label — there's no vertical multi-line text layout here the way `omarchy.clock` has one.
- **`AG-32`** An out-of-office event (`gcal-agenda-cli`'s `out_of_office`, `CLI-SPEC.md` `AG-D8`) is colored `Color.muted` on the bar label unconditionally — overriding whatever the current/upcoming state machine would otherwise pick — since it carries no join-urgency countdown to color for. The one leading calendar glyph shared by both bar layouts (the fixed icon ahead of the horizontal label, and the vertical bar's lone glyph, `AG-7`) swaps to a distinct icon (nf-md-airplane) under the same precedence as the color (current event if out-of-office, else next) — there's one glyph for the whole widget, not one per segment, so a segment title is never itself prefixed with an icon.

## Popup

- **`AG-8` (MUST)** Opens (right click) a popup listing every event of the browsed day (see Day navigation) as per-event rows, including ones already ended — a meeting running long stays joinable past its scheduled end time.
- **`AG-9`** Color-codes rows by proximity (past / current / upcoming / all-day) — see Bar/popup color model.
- **`AG-10`** A join affordance (↗) on any row with a `conference_uri`.
- **`AG-33` (MUST)** A declined event (`gcal-agenda-cli`'s `declined`, `CLI-SPEC.md` `AG-D9`) is hidden from the popup until it has ended, on any browsed day including today; from then on it's listed like any other past event, with its title struck through, so its meeting notes stay reachable via the hover sidebar. The bar label never shows a declined event — `gcal-agenda-cli` already skips them when selecting `current`/`next` (`CLI-SPEC.md` `AG-D7`), so `BarWidget.qml` needs no filtering of its own.
- **`AG-10a` (MUST)** Two pinned rows below the agenda, entirely static and event-agnostic — day navigation does not affect them: "Start a new meeting" (opens `meeting_new_url`, an ad-hoc call) and "Open Meet" (opens `meeting_overview_url`, the provider's overview screen — recent meetings, join-by-code).
- **`AG-12` (MUST)** Uses the base `Panel`/`KeyboardPanel` popout machinery so only one bar popup is open at a time.

## Day navigation

The popup's header is a day-nav control — triangle arrows either side of a centered, click-to-jump-to-today label — not a static "today" header.

- **`AG-23` (MUST)** `browsedDateIso` is `""` (the today-tracking sentinel) unless the user has explicitly navigated away — never a captured "today" date — so leaving the popup on today and reopening it after a real day has passed never shows a stale date. The "jump to today" click resets to the sentinel, not to today's literal date, for the same reason. See `../CONTEXT.md` and `../docs/adr/0001-day-browsing-sentinel.md` for the terminology and the full reasoning.
- **`AG-24` (MUST)** `effectiveDateIso` (`browsedDateIso || todayIso`) drives both the label and the data source: whenever it equals `todayIso` — sentinel, or a concrete date that happens to be today — the agenda list renders `eventsData` itself, the same payload the 60s poll already maintains for the bar label, rather than running a second fetch for information the poll already has.
- **`AG-31` (MUST)** `todayIso` is shifted by `dayStartHour`, not plain calendar midnight: before `dayStartHour`, `todayIso` is still yesterday's date. This mirrors `gcal-agenda-cli`'s own `day_bounds()` (`CLI-SPEC.md` § Day window) exactly, so the day-nav label (`AG-28`), arrow-stepping (which steps `effectiveDateIso`, itself built on `todayIso`), and the actual fetch window (`agendaProc`'s undated poll and `browseProc`'s `--date` fetch, both passed the same `dayStartHour`) always agree on which day is "today" — there is exactly one definition of "today", not a midnight-based one for the UI and a `dayStartHour`-based one for the fetch. At the default `dayStartHour` of `0` this collapses to plain midnight, i.e. no visible effect.
- **`AG-25` (MUST)** Any other day runs a dedicated one-shot `--date <iso>` fetch (`browseProc`) that is never cached — every navigation onto a day, and every popup open while parked on one, fetches it again from scratch. See `../docs/adr/0002-no-cache-for-browsed-days.md`.
- **`AG-26` (MUST)** A fetch superseded by a newer navigation is never killed — `Process.running = false` only sends SIGTERM and doesn't take effect until the child actually exits, and `gcal-agenda-cli` writes Gemini notes to disk as a side effect of every call regardless of whether its JSON output ends up displayed. It's left to finish; only its *result* is discarded, via a requested-vs-current-day check.
- **`AG-27` (MUST)** `agendaProc`'s 60s poll always targets real today regardless of what's browsed — it's what drives current/next on the bar, which must keep reflecting real time no matter which day the popup happens to be showing.
- **`AG-28`** Day labels: `"Today"`/`"Yesterday (<Weekday>)"`/`"Tomorrow (<Weekday>)"` — the weekday suffix on Yesterday/Tomorrow disambiguates since a non-zero `dayStartHour` (`AG-31`) can make the browsed date's calendar weekday non-obvious from the relative name alone (Today never needs it, since it always names the day you're actually in); a bare weekday name for the rest of the Monday–Sunday week containing today (either direction); "Last/Next `<Weekday>`" for the adjacent week; otherwise `"ddd d MMM"` (`"ddd d MMM yyyy"` once the year differs from today's) — computed by `formatDayLabel()`.
- **`AG-29`** `skipWeekends` (default on) makes arrow-stepping skip Saturday/Sunday destinations rather than moving through them — only the destination is checked, so stepping *away* from a weekend day (were the browsed day ever parked on one) is never blocked.

## Interaction

- **`AG-13` (MUST)** Left click joins the current/next meeting; right click opens the popup.
- **`AG-14` (SHOULD)** An `IpcHandler` target (`de.heimbuerger.quickshell-gcal-agenda`) so `omarchy-shell` can drive `refresh`/`open`/`close`/`toggle`.
- **`AG-15` (MUST)** A bar surface exists per monitor; `broadcast(method)` relays a call (e.g. `refresh`) to every instance so an IPC call or middle-click doesn't leave other screens stale.

## Data refresh

- **`AG-16` (MUST)** Poll `gcal-agenda-cli` on a 60s interval via `Quickshell.Io.Process` + `StdioCollector`.
- **`AG-17` (MUST)** Never let a failed or slow poll blank the widget: only a payload with `error: null` replaces `eventsData`; a script-reported error sets `fetchError` and leaves the last good payload in place. Don't simplify this to "always assign the parsed payload."
- **`AG-18` (SHOULD)** Refresh on demand, not only on the timer: on popup open, and on IPC `refresh`.
- **`AG-19`** Retry with backoff after a failure (3× at 5s), independently for the today-poll and for a browsed-day fetch — see Day navigation.
- **`AG-30` (MUST)** Every fetch failure reaches the journal, via `logFailure()`: a script-reported error, empty or unparseable output, a non-zero process exit, anything on stderr, a poll skipped because the previous fetch is still in flight, and the recovery that finally clears `fetchError`. Successful polls log nothing. Each line carries the `gcal-agenda:` prefix and the screen name (`journalctl --user -b | grep gcal-agenda`), because the bar renders every one of these failures as the same `⚠` and each monitor polls independently — without the screen name a past "⚠ on one screen only" can't be reconstructed. `gcal-agenda-cli` itself deliberately reports its failures as JSON on stdout and exits 0 (`CLI-SPEC.md` AG-D5), so the widget is the only place that can log them.

## Title normalization

Events titled `"<other> / Alice"` or `"Alice / <other>"` are rewritten to `"1-on-1 w/ <other>"`, where `Alice` is the `name` setting — entirely in `Panel.qml` (`displayTitle()`/`oneOnOnePattern`); `gcal-agenda-cli` never sees or needs a name at all, since `name` is a display-side setting, not calendar data. Every place a title is rendered (`displaySegments`, the popup row) goes through `displayTitle()` — never render `event.title` directly.

## Meeting notes rendering (consumption)

`gcal-agenda-cli` writes each event's Gemini notes as both a `.md` file and an `.html` sidecar (`notes_html_path`) — see `CLI-SPEC.md` § Meeting notes for the full pipeline (parsing, boilerplate filtering, the checklist-glyph heuristic). This plugin's hover sidebar renders the sidecar via `Text.RichText`, not `Text.MarkdownText`, specifically because Qt's Markdown importer renders with zero block-level margins (`QTBUG-75662`) — inline HTML styles bypass that since `QTextHtmlParser` reads them directly. The sidebar reads only the Summary section (`extractSummarySection()`, everything between the sidecar's `<h2>Summary</h2>` and `<h2>Transcript</h2>` markers), debounced on hover (200ms to load, 300ms to close) so sweeping the mouse across rows doesn't spawn a `cat` per row passed over.

## Chromium meeting window

Joining, starting a new meeting, and opening the overview screen all resolve their target URL **entirely client-side** from the last poll's payload (`event.conference_uri`, falling back to `meeting_overview_url`; `meeting_new_url`; or `meeting_overview_url` directly for the two pinned rows) via `launchMeeting(url)` — none of these shell out to `gcal-agenda-cli` at click time, only the launch script runs.

**QML never contains a literal meeting-provider URL** — it only ever forwards one already cached from the last poll. A new QML action needing a fixed URL gets a new top-level field in the JSON contract (following `meeting_new_url`'s pattern), not a hardcoded string.

The launch script is `root.launchScript`: the `meetingLaunchScript` setting if set, otherwise the bundled `open-meeting-chromium.sh`, invoked as `<script> <url>`. This is a deliberate boundary — the plugin and `gcal-agenda-cli` together own resolving *which* URL to open; a plain, swappable shell script owns *how* to actually open it (browser, profile, window class, monitor placement), since that's personal/system-specific. The bundled script launches Chromium (`--user-data-dir=~/.config/chromium-meeting-profile --class=chromium-meeting`) and does not pick a monitor or position the window itself — `~/.config/hypr/windows.lua`'s `chromium-meeting` rule owns all of that (float, pin, external monitor, size, position). Don't add per-monitor dispatch logic here or in a replacement script; it races that rule and can lose.

## Bar/popup color model

`colorForKind`/`upcomingColor`/`inMeetingColor`/`proximityColor` color current/next/agenda-row text from a small state machine built around only the four theme tokens that actually exist (`foreground`, `accent`, `urgent`, `muted` — there's no dedicated "success"/"active" token):

- **Not yet started**, more than `gradientWindowMinutes` (30) out: plain `barForeground`.
- **Not yet started**, inside that window: a continuous, eased `lerpColor` ramp from `barForeground` to `urgent` — not a threshold flip, since a sudden color jump reads worse than a gradual one.
- **In progress, not joined**: solid `urgent` (the gradient's natural endpoint at zero-minutes-until-start) — deliberately alarming, since the event has started with no evidence you're in it.
- **In progress, joined** (`meetingWindowOpen`, below): `Color.muted` — deliberately the *least* attention-grabbing tone, matching "free": once you're actually in the meeting there's nothing left to act on.
- **Error**: solid `urgent`, unconditionally, overriding everything else.
- **Out of office** (`AG-32`, bar label only — not the popup): solid `Color.muted`, overriding the current/upcoming state above (but not error) — an out-of-office event needs no join-urgency countdown, so it's colored the same deliberately-unremarkable tone as "in progress, joined" rather than getting a color of its own.

`urgent` is reused for both "error" and "in-progress-unjoined" on purpose — both mean "look at this now." It must not be reused for plain "you're in a meeting" with no further signal — that reads as an alarm for a normal state.

`meetingWindowOpen` is a `Timer`+`Process` polling (every 10s) whether a `chromium-meeting`-classed window currently exists (`hyprctl clients -j | jq -e 'any(.[]; .class==...)'`) — a window-manager fact, not calendar data, so it's polled directly here rather than routed through `gcal-agenda-cli`. It's a deliberately simple proxy for "are you in the meeting" (window existence, not tab URL or click tracking) chosen specifically because it also catches joining a meeting any other way (an agenda row, the pinned "Open Meet" row), not just a click this widget itself triggered — it does not disambiguate *which* event you're in if meetings overlap, an accepted approximation.

## QML implementation notes

- Any `Text` rendering a calendar-derived string (title, time range) must set `textFormat: Text.PlainText` — Qt's default `AutoText` will autodetect and mangle a title that happens to contain something tag-like (e.g. `<Standup>`).
- `Panel.qml`'s data-fetch `Process`es run `gcal-agenda-cli` via `bash -lc` — see `README.md` § uv and the login-shell PATH before changing that invocation.

## Implementation reference

Extends the shared `qs.Ui` base classes (`BarWidget.qml`, `Panel.qml`) — actually-used members:

| Member | What |
|---|---|
| `bar.fontFamily`, `bar.urgent` | live-updated theme font/color |
| `bar.run(command)` | fire-and-forget `bash -lc` exec |
| `bar.switchPanelFrom(owner, direction)` | Tab-key panel switching |
| `bar.setCenterHoverRevealSuppressed(value)` / `.centerHoverRevealSuppressed` | suppress the bar's center-section hover reveal while the popup is open |
| `root.setting(name, fallback)` | read one `manifest.json`-schema'd setting |
| `root.broadcast(method)` | call `method` on every per-monitor instance (`AG-15`) |

Richer theme tokens live on `Color` (`Commons/Color.qml`); sizing/state-fill helpers on `Style` (`Commons/Style.qml`).

Worked examples to copy from:

| Need | Read |
|---|---|
| Label + popup, IPC, settings write-back | `plugins/panels/clock/BarWidget.qml` (+ `Panel.qml`) |
| External data on an interval, retry, error state | `plugins/panels/weather/Panel.qml` |
| Month/day navigation with fixed-width chevron-flanked label | `plugins/panels/clock/Panel.qml` (`monthNav`) |

Install, settings, and the dev-loop gotchas (symlink+`realpath`, `uv`/mise, why `rescanPlugins` doesn't reliably apply edits) are all in `README.md` — not repeated here.

## Verified against

Omarchy 4.0.x, Hyprland 0.56.x, current as of the day-navigation feature (this doc describes the plugin as it stands today, not the Waybar-to-Quickshell migration it originated from).
