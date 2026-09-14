# quickshell-gcal-agenda

A Google Calendar/Meet agenda bar widget for Omarchy's Quickshell bar, backed
by a sibling `uv` project that talks to the Google Calendar/Drive/Docs/Meet
APIs directly.

## Layout

- **[`de.heimbuerger.quickshell-gcal-agenda/`](de.heimbuerger.quickshell-gcal-agenda/README.md)** — the
  Quickshell plugin itself: the bar widget and its day-agenda popup
  (`manifest.json`, `BarWidget.qml`, `Panel.qml`). This is what actually
  runs in Omarchy. It polls `gcal-agenda-cli` for data and owns all display
  formatting, including 1-on-1 title normalization. See its own README for
  installation, features, and troubleshooting.
- **[`gcal-agenda-cli/`](gcal-agenda-cli/)** — a separate `uv` project that talks to
  the Google Calendar, Drive, Docs, and Meet APIs directly: `cli.py events`
  fetches a day's agenda, writes any Gemini meeting notes it finds to
  `~/Documents/meetings/`, and prints either a plain-text summary or the
  JSON contract the plugin polls. The plugin shells out to this for every
  data fetch — no `gcalcli` dependency anymore.
- **[`dev-tools/`](dev-tools/)** — standalone scripts for developing this
  project, not shipped as part of either the plugin or the CLI.

## Google API tooling (`gcal-agenda-cli/`)

The plugin's data source.

Setup:

1. In the Google Cloud Console, enable the Calendar, Drive, Docs, and Meet
   APIs on your project, then create an OAuth client (**Desktop app**
   type). Add these scopes on the OAuth consent screen's Data Access
   section:
   - `https://www.googleapis.com/auth/calendar.readonly`
   - `https://www.googleapis.com/auth/drive.readonly`
   - `https://www.googleapis.com/auth/meetings.space.readonly`
   - `https://www.googleapis.com/auth/documents.readonly`
2. Download the client's JSON and save it as `gcal-agenda-cli/client_secret.json`
   (gitignored — never commit it).
3. From `gcal-agenda-cli/`, run `uv sync`, then `uv run cli.py auth`. This opens
   your browser for the OAuth consent flow and caches the resulting token
   in `gcal-agenda-cli/token.json` (also gitignored).

Usage: `uv run cli.py events [--date YYYY-MM-DD] [--meeting-code CODE] [--day-start-hour H] [--json]`.
Without `--date`, it uses whichever `--day-start-hour`-anchored window `now`
falls in (default hour 6), matching the plugin's own day-boundary rule.
Every matching event with a "Notes by Gemini" attachment gets a Markdown
note written to `~/Documents/meetings/<date>-<weekday>/`, front matter
linking back to the Calendar event and to the doc's Notes/Transcript tabs,
regardless of `--json` — that flag only changes what's printed to stdout
(the bar-widget JSON contract vs. a plain-text summary with API/disk timing).

What's there:

| File | Purpose |
|---|---|
| `cli.py` | The CLI itself — `auth` and `events`, both thin wrappers over `backend/` |
| `backend/auth.py` | OAuth credential loading/refresh/consent |
| `backend/docs.py` | Tab-aware Google Docs helpers (Docs API `includeTabsContent`) |
| `backend/calendar.py` | All the real logic: finding events, current/next selection, writing meeting notes, building the JSON contract |

## Dev tools

- `dev-tools/preview_html.py <html_file> <out_png>` — renders an HTML
  fragment through the exact same `Text {textFormat: Text.RichText}` setup
  the hover sidebar uses (same font/size/width), headlessly, and saves a
  PNG. For checking sidebar rendering changes (spacing, bullet/checkbox
  glyphs, etc.) without a running Quickshell session or a real hover.
  Requires `qml6` (part of `qt6-declarative`) on PATH.

## License

MIT
