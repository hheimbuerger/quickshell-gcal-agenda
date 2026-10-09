# Spec — gcal-agenda-cli

A `uv` Python project with direct Google Calendar/Drive/Docs/Meet API access — no `gcalcli`, no shell-parsed TSV. It fetches a day's events, writes any Gemini meeting notes it finds to disk, and prints either the `events --json` contract the Quickshell plugin (`../de.heimbuerger.quickshell-gcal-agenda/`, see its own `PLUGIN-SPEC.md`) polls, or a plain-text summary for terminal use. It is independently runnable and useful on its own — the plugin is one consumer, not the only one.

`AG-n` requirement IDs are stable and referenced from code comments and the plugin's own spec; keep them when editing this document.

## Scope

- Fetch a day's Calendar events (optionally narrowed to one meeting code), select current/next, emit them as JSON or plain text.
- Read Gemini meeting notes off the paired Google Doc for each event that has one, and write them to disk as Markdown (plus an HTML sidecar) — always, as a side effect of every `events` call, independent of `--json`.
- Out of scope: writing to the calendar, multi-calendar support (only `primary` is ever queried), anything presentation-specific (colors, countdowns, title rewriting) — that's the plugin's job on the raw data this emits.

## Auth

`backend/auth.py`'s `get_credentials()` is shared by every module that needs an API client. One-time setup: an OAuth "Desktop app" client downloaded from the Google Cloud Console as `client_secret.json`, then `uv run cli.py auth` to consent and cache `token.json`. Later calls refresh the token silently — except when `SCOPES` has grown since the cached token was minted, since refreshing only reissues access for the scopes originally consented to; `get_credentials()` detects that by checking the token file's own recorded scopes before trusting it, and falls back to a fresh consent flow rather than handing back a token missing a scope a caller needs.

## Commands

```
uv run cli.py auth                                      # OAuth consent flow, caches token.json
uv run cli.py events                                     # today, plain text
uv run cli.py events --json                              # today, bar-widget JSON contract
uv run cli.py events --date 2026-09-01                   # a specific day, plain text
uv run cli.py events --meeting-code abc-defg-hij --date 2026-09-01
```

`events` flags:

- `--date YYYY-MM-DD` — a specific day; omit for "whichever day `now` currently falls in" (see Day window below). The Quickshell plugin uses this for its day-navigation popup — every day other than today gets its own `--date` call, never cached (see the plugin's `PLUGIN-SPEC.md` § Day navigation).
- `--meeting-code CODE` — narrows to events whose resolved Meet code matches (`event_meeting_code()`), e.g. for scripting against one specific meeting.
- `--day-start-hour H` (0-23, default 0) — only affects the window when `--date` is omitted; an explicit `--date` is always anchored to that date's own `day_start_hour:00`, regardless of what hour `now` currently is.
- `--json` — print the full bar-widget JSON contract (below) instead of a plain-text one-line-per-event summary.

`events` always writes Gemini meeting notes to disk for every matching event that has one (see Meeting notes below), regardless of `--json` — the flag only changes what's printed to stdout, never what's fetched or written.

## Day window

A "day" is `[day_start_hour:00, day_start_hour:00 next calendar day)`, not midnight to midnight (`day_bounds()`, `backend/calendar.py`) — so with e.g. `day_start_hour=6`, at 1am you're still in yesterday's window, and an 8am event doesn't appear until 6am actually arrives. Without `--date`, `day_bounds()` picks whichever such window `now` currently falls in; with `--date`, the window is anchored to that date's own `day_start_hour:00` regardless of what "now" is — both a manual `--date` call and the plugin's day-navigation popup rely on this so day-start-hour semantics stay correct no matter which day is requested. `day_start_hour` defaults to `0`, i.e. plain midnight-to-midnight — a non-zero value is an opt-in for someone who thinks of the early-morning hours as still "yesterday" (see the plugin's `PLUGIN-SPEC.md` `AG-31`, which shifts the plugin's own notion of "today" — the day-nav label and arrow-stepping — by this exact same value, so the UI and the fetched window never disagree on which day is "today").

`fetch_calendar_events()` re-checks every all-day event's own `[start, end)` date range against the window's start date after the Calendar API call, since `timeMin`/`timeMax` alone can leak an all-day event whose local midnight falls just before `day_end` into a shifted (non-midnight) window — e.g. a next-day marker leaking into today's fetch window.

## Declined events

An event you RSVP'd "no" to stays in `events[]`, flagged `declined: true` (`AG-D9`), and its Gemini notes are written like any other event's — after the fact, a declined meeting's notes and transcript are exactly what you'd want to catch up on. It is never selected as `current` or `next` (`AG-D7`), so a consumer driving a "what's on now" display off those two fields never sees it there. Whether to show a declined event in a full agenda listing is a presentation decision left to the consumer.

`is_declined()` decides it off the attendee entry the API marks `self: true` — the one representing the `primary` calendar's own owner — having `responseStatus: "declined"`. Events with no attendees at all (an appointment you created for yourself, a working-location marker) have no self entry and so are never declined. `needsAction` and `tentative` both count as not declined: only an explicit "no" sets the flag. This has to be computed client-side: `events.list` has no `showDeclined`-style parameter, and the Calendar web UI's "Show declined events" setting is UI-only, so declined events come back from the API like any other.

## The `events --json` contract

```jsonc
{
  "generated_at": "...", "error": null,
  "current": "<event id or null>", "next": "<event id or null>",
  "meeting_new_url": "...", "meeting_overview_url": "...",
  "events": [ { "id", "title", "start", "end", "all_day", "out_of_office",
                "declined", "location", "conference_uri", "html_link",
                "notes_path", "notes_html_path", "notes_summary_link" } ]
}
```

- **`AG-D1` (MUST)** `events[]` contains every event from start-of-day to end-of-day (per Day window above), ordered by start time, including all-day events (`all_day: true`), events that have already ended, and events you declined (`declined: true`, see Declined events above). This CLI does not pre-filter for presentation — a consumer that only wants remaining or accepted events filters client-side.
- **`AG-D2` (MUST)** `start`/`end` are ISO 8601 local datetimes (`datetime.isoformat()`), one string each — not a split date/time pair.
- **`AG-D3` (MUST)** `conference_uri` (`resolved_conference_uri()`) is pre-resolved: the Meet entry point from `conferenceData` if present, else the `hangoutLink` fallback. A consumer should not re-apply that fallback itself.
- **`AG-D4` (MUST)** No markup, no HTML escaping, no formatting of any kind in `title`/`location` — raw Calendar data only. Presentation (colors, countdowns, title rewriting) is entirely a consumer's job.
- **`AG-D5` (MUST)** Exit 0 with `"error": "<message>"` and `"events": []` when the fetch fails — `cli.py`'s `--json` path always catches and re-emits as this shape rather than letting an exception reach a non-zero exit, so a consumer polling this on a timer never gets nothing to render an error state from. `meeting_new_url`/`meeting_overview_url` stay populated even in the error payload, since they're static constants unrelated to whether the calendar fetch itself succeeded.
- **`AG-D6`** `title` is the raw Calendar summary; there is no `raw_title` companion field, and no `calendar` field either — this only ever queries `primary`.
- **`AG-D7` (MUST)** `current` is the **earliest-started** non-declined event among any that overlap `now`, and `next` the earliest non-declined event starting after it — declined events are skipped by both (`select_current_and_next()`), not whichever comes last in list order — the selection loop assigns `current` only once (first match wins), relying on the Calendar API's `orderBy=startTime`. A confirmed bug in an earlier version's selection loop picked the last overlap instead of the first; this is the fixed behavior.
- `notes_path`/`notes_html_path` are this call's just-written Gemini-notes files on disk (see Meeting notes below), or `null` if the event has none. `notes_summary_link` is Google's own deep link to the notes doc's Summary tab — Google's URL, not a local file.
- **`AG-D8`** `out_of_office` (`is_out_of_office()`) is `true` when the Calendar API's own `eventType` is `"outOfOffice"` — a property of the event's type, not a title/summary heuristic. It's a consumer coloring/iconography signal only; out-of-office events are not filtered out of `events[]`.
- **`AG-D9`** `declined` (`is_declined()`) is `true` when you RSVP'd "no" (see Declined events above). Like `out_of_office`, it's a consumer signal, not a filter: declined events stay in `events[]`, with notes paths populated as usual.

## Meeting notes

For every event with a `"Notes by Gemini"` attachment (`gemini_notes_document_id()`, matched by attachment title, then the Drive doc ID parsed out of its `fileUrl`), `process_day()` fetches the paired Google Doc and writes a note to `~/Documents/meetings/<date>-<weekday>/<time>-<slug>.md` (plus an HTML sidecar, same stem, `.html`) — every `events` call, `--json` or not, for every matching event, as a side effect independent of what gets printed to stdout.

### Reading the Doc

The Docs API never hands back Markdown or HTML — `documents.get(includeTabsContent=True)` returns a structured paragraph tree (`namedStyleType` for headings, `textStyle.bold`, `paragraph.bullet`, `textStyle.link.url`). `backend/docs.py`'s `_parse_tab_blocks` does a one-time simplified flattening of that tree into blocks (heading level / bullet / plain, each with runs of text/bold/link); `extract_tab_text` and `extract_tab_html` are two independent renderers over that same block list, emitting Markdown and inline-styled HTML respectively.

The notes doc has two tabs, matched positionally (`tabs[0]`/`tabs[1]`) rather than by title — Google names them differently depending on whether full transcription was enabled for the call ("Notes"/"Transcript" when it was, "Quick notes"/"Full notes" when it wasn't, confirmed against two real meetings with the same doc shape but different tab titles), but tab order is stable. `fetch_note_tabs()` is the API-calling half (kept separate from `save_note_file()` so a caller can time API-retrieval and disk-I/O separately, see `process_day`'s `timings`).

### Filtering Meet/Gemini's own boilerplate

`_parse_tab_blocks` drops Google Meet/Gemini's own product-nag paragraphs before either renderer ever sees them (`_is_boilerplate_block`, matched by known substring: "rate the new Quick notes tab", "view the full notes", "you should review Gemini's notes", the satisfaction-survey line). Matched by substring rather than position or a fixed count, since which of these appear, and where (sometimes a leading paragraph before the tab's own content, always some subset at the end), isn't consistent between documents — confirmed comparing two real notes docs where one had the opening survey-invite paragraph and the other didn't, and only one of the two also had the trailing satisfaction-survey line.

### Checklist vs. plain bullets

Bullets render checkmark-style (`☐` in HTML, `- [ ]` GFM task-list syntax in Markdown) instead of plain (`•`/`- `) based on whether the paragraph's Docs list has an explicit `glyphSymbol` at its nesting level — present means an ordinary bullet, absent means Gemini's "Next steps" (action-item) list style. This is an **empirical signal, not a documented Docs API contract**: the REST API schema (`NestingLevel` in the Docs API v1 discovery doc) has no "checklist" concept at all, and `glyphType` is documented as ordered-list-only — `glyphSymbol` is the field that actually governs unordered/bullet appearance in practice. Confirmed against two independent real Gemini notes documents (both showed the same pattern: the ordinary discussion bullets' list has `glyphSymbol: "●"`, the "Next steps" list has none); if a future note's action-item list ever does carry a `glyphSymbol`, it renders as an ordinary bullet, an accepted degradation rather than a crash.

The rendered glyph is an **open box** (`☐`), not a checkmark — confirmed by dumping a full raw "Next steps" paragraph end to end that there's no checked/unchecked field anywhere in the structure (no `strikethrough`, nothing else). These are freshly-generated suggestions Gemini never marks done itself, so a checkmark would claim a completion state that was never actually determined.

### Writing to disk

`save_note_file()` writes the `.md` (real Markdown, YAML front matter with title/date/start/end/calendar and Meet links/attendees, then `## Summary` / `## Transcript`) and an `.html` sidecar with inline `style="..."` margins on every element. The sidecar exists purely because Qt's `Text.MarkdownText` (the plugin's hover sidebar) renders Markdown with zero block-level margins (`QTBUG-75662`, a real still-open Qt bug: its Markdown importer doesn't preserve which block came from which Markdown element, so a stylesheet has nothing to attach to) — inline HTML styles bypass that since `QTextHtmlParser` reads them directly, so the plugin renders the sidecar via `Text.RichText` instead.

Use `../dev-tools/preview_html.py` to check a rendering change (spacing, glyphs, margins) against real or synthetic HTML without needing a running Quickshell session or a real hover — see its own docstring.

## Verified against

Google Calendar API v3, Docs API v1, as observed against real meeting notes docs, refreshed alongside the Quickshell plugin's day-navigation feature.
