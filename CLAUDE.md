# quickshell-gcal-agenda (de.heimbuerger.quickshell-gcal-agenda)

An Omarchy 4 (Quickshell) bar-widget plugin. `gcal-agenda-cli/` (a sibling
`uv` project, direct Google Calendar/Drive/Docs/Meet API access) fetches
the agenda; `manifest.json` + `BarWidget.qml` + `Panel.qml` render it on the
bar and in a day-agenda popup. The plugin QML lives in
`de.heimbuerger.quickshell-gcal-agenda/`, which *is* the plugin source —
it's symlinked from `~/.config/omarchy/plugins/de.heimbuerger.quickshell-gcal-agenda`
(see `de.heimbuerger.quickshell-gcal-agenda/README.md` § Installation), not copied there.

See `de.heimbuerger.quickshell-gcal-agenda/PLUGIN-SPEC.md` for the full requirements/design
doc this was built from (`AG-n` IDs referenced below trace back to it) — it
predates the switch from `gcalcli` to `gcal-agenda-cli` and describes the
gcalcli-era script in places; the sections below are the current source of
truth on the data-fetch side.

## Architecture

- **Data (`gcal-agenda-cli/`)**: a separate `uv` project (see its own
  README/CLAUDE.md-equivalent for its internal structure) that talks to the
  Calendar/Docs APIs directly, run via `uv run cli.py events --json
  --day-start-hour H`. Fetches the whole "day" window, not just from `now`
  (the popup needs to show already-ended meetings, `AG-D1`), and picks
  current/next. Independently runnable from a terminal. It does **not**
  normalize titles — that moved to QML (see Title normalization below) —
  and it does more than the widget needs: it also writes any Gemini
  meeting notes it finds to `~/Documents/meetings/` as a side effect of
  every call, `--json` or not.
- **Day boundary**: a "day" is `[dayStartHour:00, dayStartHour:00 next
  calendar day)` — `gcal-agenda-cli`'s `day_bounds()` picks whichever such
  window `now` falls in when no explicit date is given, default
  `dayStartHour=6`, not midnight-to-midnight. So at 1am you're still in
  yesterday's window; an 8am event doesn't appear until 6am actually
  arrives. Configurable per `--day-start-hour` (CLI) / `dayStartHour`
  (plugin setting, see README.md).
- **The API round-trip is the expensive part**, same as `gcalcli` before
  it. Two things route around unnecessary fetches: joining/starting/
  overview all resolve their URL from the *already-polled* payload
  (`conference_uri`, `meeting_new_url`, `meeting_overview_url` — see
  Chromium meeting window below) rather than shelling out again, and the
  meeting-launch step itself never touches `gcal-agenda-cli` at all, only
  the launch script. Don't reintroduce a fetch on the click path — that's
  the latency this was built to avoid.
- **Presentation (QML)**: `Panel.qml` polls `gcal-agenda-cli` every 60s via
  `Quickshell.Io.Process` and owns all display state (colors, countdown,
  popup) *and* presentation formatting, including 1-on-1 title
  normalization. `BarWidget.qml` is a thin shell that reads that state and
  renders the bar label + click routing. This split (the CLI emits raw
  JSON; QML does all formatting/coloring) is deliberate — see
  `PLUGIN-SPEC.md` §4 (written when the data side normalized titles itself;
  that specific division of labor has since moved, the raw-JSON-in/
  formatting-in-QML principle hasn't).
- **Invocation**: the `Process` in `Panel.qml` runs `gcal-agenda-cli` via
  `bash -lc`, i.e. a login shell — needed because `uv` is mise-managed
  (shim at `~/.local/share/mise/shims/uv`, no `~/.local/bin/uv`) and
  Quickshell's own process environment doesn't reliably carry that shim
  directory on PATH. Do not invoke `uv` as a bare argv without the
  `bash -lc` wrapper — that reintroduces the exact PATH problem the old
  Waybar module had.
- **Finding gcal-agenda-cli**: `Panel.qml`'s `pluginDir` is *not* a
  hardcoded absolute string — it's `urlToPath(Qt.resolvedUrl("."))`, the
  same relative-to-this-file resolution `BarWidget.qml` already uses to
  find `Panel.qml`. The `Process` command then does
  `cd "$(realpath <pluginDir>)/../gcal-agenda-cli"` rather than a plain
  `cd <pluginDir>/../gcal-agenda-cli`: this plugin directory is itself
  reached through a symlink, and a bare `cd ..` after following a symlink
  lands in the symlink's own parent (`~/.config/omarchy/plugins`), not the
  real filesystem parent — confirmed directly against this checkout.
  `realpath` canonicalizes first, so it's correct regardless of whether
  Quickshell hands QML the symlink path or an already-resolved real one.
  Don't regress this back to a plain `cd ..` or a literal path string.

## The `events` JSON contract

`uv run cli.py events --json --day-start-hour H` in `gcal-agenda-cli/` is
what the plugin polls. Shape:

```jsonc
{
  "generated_at": "...", "error": null,
  "current": "<event id or null>", "next": "<event id or null>",
  "meeting_new_url": "...", "meeting_overview_url": "...",
  "events": [ { "id", "title", "start", "end", "all_day",
                "location", "conference_uri", "html_link",
                "notes_path", "notes_html_path", "notes_summary_link" } ]
}
```

- `events[]` covers the whole day (start-of-day to end-of-day), including
  past and all-day events — the widget/popup filters, the CLI doesn't.
- `error` is a string (with `events: []`) when the fetch fails; the CLI
  always exits 0 on `--json` so a bad payload never hides the widget
  (`AG-D5`). `meeting_new_url`/`meeting_overview_url` stay populated even
  on error, since they're static constants unrelated to whether the
  calendar fetch itself succeeded — the pinned rows should keep working.
- `current`/`next` only ever reference timed (non-all-day) events, and
  `current` picks the **earliest-started** event among overlaps — the
  selection loop only assigns `current` once (first match wins), relying on
  the Calendar API's `orderBy=startTime` (`AG-D7` — a confirmed bug in the
  original gcalcli-era selection logic, ported forward fixed).
- `conference_uri` is pre-resolved with the `hangoutLink` fallback already
  applied — don't re-apply that fallback in QML.
- `notes_path`/`notes_html_path` are this poll's Gemini-notes files on disk
  (see Meeting notes rendering below), or null if the event has no notes.
  `notes_summary_link` is Google's own deep link to the notes doc's Summary
  tab (`?tab=t.xxx`), separate from those — it's Google's URL, not a local
  file, used for the sidebar's "Full notes" link.
- `title` is the **raw** Calendar summary — no `raw_title` field exists
  because there's nothing to distinguish it from anymore. Title
  normalization is QML's job now (see below).
- No `calendar` field — the old gcalcli-era contract carried one for
  multi-calendar support; `gcal-agenda-cli` only ever queries `primary`.

## Meeting notes rendering

`gcal-agenda-cli/backend/docs.py` reads the Docs API's structured paragraph
tree for a Gemini notes tab (there's no Markdown/HTML export mode that's
tab-aware) and does a one-time simplified flattening into blocks — heading
level, bullet, or plain, each with runs of text/bold/link — via
`_parse_tab_blocks`. `extract_tab_text` and `extract_tab_html` are two
independent renderers over that same block list. `save_note_file` writes
both: the `.md` (real Markdown, for the file the user reads) and an
`.html` sidecar (`notes_html_path`) with inline `style="..."` margins,
specifically for the bar widget's hover sidebar to render via
`Text.RichText` — `Text.MarkdownText` renders with zero block-level
margins (`QTBUG-75662`, a real still-open Qt bug: its Markdown importer
doesn't preserve which block came from which Markdown element, so a
stylesheet has nothing to attach to; inline HTML styles bypass this since
`QTextHtmlParser` reads them directly).

`_parse_tab_blocks` also drops Google Meet/Gemini's own product-nag
paragraphs (`_is_boilerplate_block`, matched by known substring — "rate the
new Quick notes tab", "view the full notes", "you should review Gemini's
notes", the satisfaction-survey line) before either renderer sees them, so
neither the `.md` nor the `.html` sidecar ever carries them. Matched by
substring rather than position or a fixed count: which of these appear, and
where (sometimes a leading paragraph before the tab's own content, always
some subset at the end), isn't consistent between documents — confirmed
directly comparing two real notes docs where one had the opening
survey-invite paragraph and the other didn't, and only one of the two also
had the trailing satisfaction-survey line.

Bullets are checkmark-rendered (`✓` in HTML, `- [ ]` GFM task-list syntax
in Markdown) instead of plain (`•`/`- `) based on whether the paragraph's
Docs list has an explicit `glyphSymbol` at its nesting level — present
means an ordinary bullet, absent means Gemini's "Next steps" (action-item)
list style. This is an **empirical signal, not a documented Docs API
contract** — the REST API schema (`NestingLevel` in the Docs API v1
discovery doc) has no "checklist" concept at all; `glyphType` is
documented as ordered-list-only, `glyphSymbol` as the field that actually
governs unordered/bullet appearance. Confirmed against two independent
real Gemini notes documents (both showed the same pattern: the ordinary
discussion bullets' list has `glyphSymbol: "●"`, the "Next steps" list has
none), but if a future note's action-item list ever does carry a
`glyphSymbol`, it'll just render as an ordinary bullet — accepted
degradation, not a crash.

The rendered glyph is an **open box** (`☐`), not a checkmark — confirmed by
dumping a full raw "Next steps" paragraph end to end that there's no
checked/unchecked field anywhere in the structure (no `strikethrough`,
nothing else), and these are freshly-generated suggestions Gemini never
marks done itself, so a checkmark would claim a completion state that was
never actually determined.

Use `dev-tools/preview_html.py` to check a rendering change (spacing,
glyphs, margins) against real or synthetic HTML without needing a running
Quickshell session or a real hover — see its own docstring.

## Title normalization

Events titled `"<other> / Alice"` or `"Alice / <other>"` are rewritten to
`"1-on-1 w/ <other>"`, where `Alice` is the widget's `name` setting. This
now lives entirely in `Panel.qml` (`displayTitle()`/`oneOnOnePattern`) —
`gcal-agenda-cli` never sees or needs a name at all. It moved here
specifically because `name` is a QML-side widget setting, not calendar
data; the CLI having to take `--name` just to hand back a differently-cased
string was backwards. Every place a title is rendered (`displaySegments`,
the popup row) must go through `displayTitle()` — don't render
`event.title` directly.

## Day navigation

The popup's header is a day-nav control (triangle arrows either side of a
centered, click-to-jump-to-today label), not a static "today" header — see
`CONTEXT.md` and `docs/adr/0001-day-browsing-sentinel.md` /
`docs/adr/0002-no-cache-for-browsed-days.md` for the terminology and the
reasoning behind the two decisions below; this section is the pointer from
the code back to those.

- `browsedDateIso` is `""` (the today-tracking sentinel) unless the user has
  explicitly navigated away — never a captured "today" date — so leaving the
  popup on today and reopening it after a real day has passed never shows a
  stale date. The "jump to today" click resets to the sentinel, not to
  today's literal date, for the same reason.
- `effectiveDateIso` (`browsedDateIso || todayIso`) drives both the label and
  the data source: whenever it equals `todayIso` — sentinel or a concrete
  date that happens to be today — the agenda list renders `eventsData`
  itself, the same payload the 60s poll (`agendaProc`) already maintains for
  the bar label, rather than running a second fetch for information the
  poll already has.
- Any other day runs a dedicated one-shot `--date <iso>` fetch (`browseProc`)
  that is never cached: every navigation onto a day, and every popup open
  while parked on one, fetches it again from scratch. A fetch superseded by
  a newer navigation is never killed (`Process.running = false` only sends
  SIGTERM and doesn't take effect until the child actually exits, confirmed
  against this Quickshell version) — it's left to finish, since
  `gcal-agenda-cli` writes Gemini notes to disk as a side effect of every
  call regardless of whether its JSON output ends up displayed; only its
  *result* is discarded via a requested-vs-current-day check.
- `agendaProc`'s 60s poll always targets real today regardless of what's
  browsed — it's what drives current/next on the bar, which must keep
  reflecting real time no matter which day the popup happens to be showing.
- Day labels ("Today"/"Yesterday"/"Tomorrow", a bare weekday name within the
  Monday-Sunday week containing today, "Last/Next `<Weekday>`" for the
  adjacent week, otherwise `"ddd d MMM"` / `"ddd d MMM yyyy"` once the year
  differs) are computed by `formatDayLabel()`; `skipWeekends` (a
  `manifest.json` boolean, default `true`) makes arrow-stepping skip
  Saturday/Sunday destinations rather than moving through them.
- The pinned "start a new meeting"/"open Meet overview" rows are entirely
  static and event-agnostic — day navigation doesn't touch them at all.

## Chromium meeting window

Joining, starting a new meeting, and opening the overview screen all
resolve their target URL **entirely client-side** from the last poll's
payload — `event.conference_uri` (falling back to `meeting_overview_url`
if the event has none), `meeting_new_url`, or `meeting_overview_url`
directly for the two pinned rows — via `launchMeeting(url)` in `Panel.qml`.
None of these shell out to `gcal-agenda-cli` at click-time at all; the only
process spawned is the launch script itself.

The launch script is `root.launchScript`: the `meetingLaunchScript` plugin
setting if set, otherwise the bundled
`de.heimbuerger.quickshell-gcal-agenda/open-meeting-chromium.sh`, invoked
as `<script> <url>`. This is a deliberate boundary: **the plugin and
`gcal-agenda-cli` together own resolving *which* URL to open; a plain,
swappable shell script owns *how* to actually open it** (browser, profile,
window class, monitor placement) — that's personal/system-specific, not
something either owns an opinion on beyond a working default. The bundled
script launches Chromium (`--user-data-dir=~/.config/chromium-meeting-profile
--class=chromium-meeting`) and does **not** pick a monitor or position the
window — `~/.config/hypr/windows.lua`'s `chromium-meeting` rule owns all of
that (float, pin, external monitor, size, position). A prior version raced
that rule with its own workspace/monitor dispatch and sometimes lost; that
logic was removed entirely rather than patched (`AG-20`, `AG-21`) — don't
reintroduce per-monitor dispatch, here or in a replacement script.

**QML never contains a literal meeting-provider URL** — it only ever
forwards one it already has cached from the last poll. If you add another
QML action that needs a fixed URL, add it to the JSON contract (a new
top-level field, following `meeting_new_url`'s pattern) rather than
hardcoding it in QML.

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
here rather than routed through `gcal-agenda-cli` (which stays scoped to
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
