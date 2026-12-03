"""Calendar-API domain logic: finding events for a day (optionally narrowed
to one meeting code), computing current/next, and writing any Gemini
meeting notes out as Markdown under ~/Documents/meetings/.

This is the one place both `cli.py events --json` (the bar-widget contract)
and its plain-text sibling are built on — they differ only in what they
print, not in what they fetch or write.
"""

import os
import re
import time
from datetime import datetime, timedelta, tzinfo
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from backend.docs import extract_tab_html, extract_tab_text, tab_url


def local_timezone() -> tzinfo:
    """The system's IANA zone ($TZ, else /etc/localtime), not the fixed
    offset `datetime.now().astimezone()` gives: a --date on the other side of
    a DST change would otherwise get a day window shifted by an hour.
    """
    tz_name = os.environ.get("TZ", "").removeprefix(":")
    if tz_name:
        try:
            return ZoneInfo(tz_name)
        except (ZoneInfoNotFoundError, ValueError):
            pass
    with open("/etc/localtime", "rb") as f:
        return ZoneInfo.from_file(f, key="localtime")


TIMEZONE = local_timezone()
MEETINGS_DIR = Path.home() / "Documents" / "meetings"
DOC_URL_RE = re.compile(r"/d/([a-zA-Z0-9_-]+)")
GEMINI_NOTES_TITLE = "Notes by Gemini"
MEETING_NEW_URL = "https://meet.google.com/new"
MEETING_OVERVIEW_URL = "https://meet.google.com"
DEFAULT_DAY_START_HOUR = 0


# --- Day window -------------------------------------------------------

def day_bounds(day_start_hour: int = DEFAULT_DAY_START_HOUR, date_str: str | None = None) -> tuple[datetime, datetime]:
    """The [start, end) window for a "day" that runs from day_start_hour to
    day_start_hour the next calendar day, not midnight to midnight.

    With date_str, the window is anchored to that date. Without it, the
    window is whichever such window `now` currently falls in (before
    day_start_hour, you're still in the *previous* day's window) — this is
    what a bare `events` call (no --date) uses, matching the live widget.
    """
    if date_str:
        anchor = datetime.strptime(date_str, "%Y-%m-%d").replace(tzinfo=TIMEZONE)
        start = anchor.replace(hour=day_start_hour, minute=0, second=0, microsecond=0)
    else:
        now = datetime.now(TIMEZONE)
        today_start = now.replace(hour=day_start_hour, minute=0, second=0, microsecond=0)
        start = today_start if now >= today_start else today_start - timedelta(days=1)
    return start, start + timedelta(days=1)


# --- Event predicates/formatting ---------------------------------------

def is_all_day(event: dict) -> bool:
    return "dateTime" not in event.get("start", {})


def has_meeting(event: dict) -> bool:
    return bool(event.get("hangoutLink") or event.get("conferenceData"))


def is_out_of_office(event: dict) -> bool:
    return event.get("eventType") == "outOfOffice"


def format_interval(event: dict) -> str:
    """Local HH:MM-HH:MM, "all day" for an all-day event, or HH:MM-next if
    the event's end falls on a later calendar day than its start.
    """
    if is_all_day(event):
        return "all day"

    start_dt = datetime.fromisoformat(event["start"]["dateTime"]).astimezone(TIMEZONE)
    start_str = f"{start_dt:%H:%M}"

    end_raw = event.get("end", {}).get("dateTime")
    if not end_raw:
        return start_str

    end_dt = datetime.fromisoformat(end_raw).astimezone(TIMEZONE)
    if end_dt.date() != start_dt.date():
        return f"{start_str}-next"
    return f"{start_str}-{end_dt:%H:%M}"


def event_meeting_code(event: dict) -> str | None:
    hangout_link = event.get("hangoutLink")
    if hangout_link:
        return hangout_link.rstrip("/").rsplit("/", 1)[-1]
    for entry_point in event.get("conferenceData", {}).get("entryPoints", []):
        if entry_point.get("entryPointType") == "video":
            return entry_point.get("uri", "").rstrip("/").rsplit("/", 1)[-1]
    return None


def resolved_conference_uri(event: dict) -> str | None:
    for entry_point in event.get("conferenceData", {}).get("entryPoints", []):
        if entry_point.get("entryPointType") == "video":
            return entry_point.get("uri")
    return event.get("hangoutLink")


def gemini_notes_document_id(event: dict) -> str | None:
    for attachment in event.get("attachments", []):
        if attachment.get("title") == GEMINI_NOTES_TITLE:
            match = DOC_URL_RE.search(attachment.get("fileUrl", ""))
            if match:
                return match.group(1)
    return None


def is_declined(event: dict) -> bool:
    """True if you RSVP'd "no", decided off the attendee entry the API marks
    with `self: true`. The Calendar API returns declined events like any
    other (`events.list` has no showDeclined parameter, and the web UI's
    "show declined events" setting doesn't reach the API).
    """
    return any(
        attendee.get("responseStatus") == "declined"
        for attendee in event.get("attendees", [])
        if attendee.get("self")
    )


def _covers_date(event: dict, date_str: str) -> bool:
    """True if an all-day event's [start, end) date range covers date_str."""
    start = event["start"].get("date")
    end = event["end"].get("date")
    return bool(start and end and start <= date_str < end)


# --- Fetching ------------------------------------------------------------

def fetch_calendar_events(calendar_service, day_start: datetime, day_end: datetime) -> list[dict]:
    """Events in [day_start, day_end), declined ones included, with the
    day_start_hour-shifted-window leakage fixed: Calendar API's
    timeMin/timeMax still includes an all-day event whose local midnight falls
    before day_end even when day_end isn't itself midnight (e.g. a next-day
    marker leaking into today's 6am-6am window), so all-day events are
    re-checked against day_start's own date.
    """
    events_result = (
        calendar_service.events()
        .list(
            calendarId="primary",
            timeMin=day_start.isoformat(),
            timeMax=day_end.isoformat(),
            singleEvents=True,
            orderBy="startTime",
        )
        .execute()
    )
    events = events_result.get("items", [])
    window_date = day_start.date().isoformat()
    return [e for e in events if not is_all_day(e) or _covers_date(e, window_date)]


def select_current_and_next(events: list[dict], now: datetime) -> tuple[dict | None, dict | None]:
    """Pick the in-progress and next timed event you haven't declined.
    Assumes events is start-time ascending (Calendar API's
    orderBy=startTime), so the first overlap found is the earliest-started
    one.
    """
    current = None
    next_event = None
    for event in events:
        if is_all_day(event) or is_declined(event):
            continue
        start = datetime.fromisoformat(event["start"]["dateTime"])
        end_raw = event.get("end", {}).get("dateTime")
        end = datetime.fromisoformat(end_raw) if end_raw else start
        if current is None and start <= now < end:
            current = event
        elif next_event is None and start > now:
            next_event = event
    return current, next_event


# --- JSON contract ---------------------------------------------------

def event_to_json(
    event: dict,
    notes_paths: dict[str, str] | None = None,
    notes_html_paths: dict[str, str] | None = None,
    notes_summary_links: dict[str, str] | None = None,
) -> dict:
    start_field = event["start"]
    end_field = event.get("end", {})
    start = start_field.get("dateTime") or f"{start_field['date']}T00:00:00"
    end = end_field.get("dateTime") or (f"{end_field['date']}T00:00:00" if end_field.get("date") else None)
    return {
        "id": event["id"],
        "title": event.get("summary", ""),
        "start": start,
        "end": end,
        "all_day": is_all_day(event),
        # The Calendar API's own `eventType`, not a title/summary heuristic —
        # a consumer's coloring/iconography signal, not a filter (these stay
        # in events[] like any other event).
        "out_of_office": is_out_of_office(event),
        # You RSVP'd "no" (see is_declined). Never current/next, but still in
        # events[] so a consumer can show it (and its Gemini notes) after
        # the fact — hiding it is a presentation decision, not ours.
        "declined": is_declined(event),
        "location": event.get("location") or "",
        "conference_uri": resolved_conference_uri(event),
        "html_link": event.get("htmlLink"),
        # Path to this poll's Markdown note (see save_note_file), or null if
        # this event has no Gemini notes. Lets a consumer (e.g. the bar
        # widget's hover sidebar) read the Summary/Transcript sections
        # straight off disk without re-deriving our file-naming scheme.
        "notes_path": (notes_paths or {}).get(event["id"]),
        # Same note, rendered as inline-styled HTML instead of Markdown —
        # written alongside the .md file (see save_note_file). Qt's
        # Text.MarkdownText renders Markdown with zero block-level margins
        # (QTBUG-75662); this sidecar exists purely so a QML consumer can
        # render via Text.RichText instead and actually get spacing.
        "notes_html_path": (notes_html_paths or {}).get(event["id"]),
        # The Google Docs deep link to the actual Gemini notes tab, for a
        # "full meeting notes" link — separate from notes_path/
        # notes_html_path, which are our own local files, not Google's URL.
        "notes_summary_link": (notes_summary_links or {}).get(event["id"]),
    }


def build_events_payload(
    events: list[dict],
    notes_paths: dict[str, str] | None = None,
    notes_html_paths: dict[str, str] | None = None,
    notes_summary_links: dict[str, str] | None = None,
) -> dict:
    now = datetime.now(TIMEZONE)
    current, next_event = select_current_and_next(events, now)
    return {
        "generated_at": now.isoformat(),
        "error": None,
        "current": current["id"] if current else None,
        "next": next_event["id"] if next_event else None,
        "meeting_new_url": MEETING_NEW_URL,
        "meeting_overview_url": MEETING_OVERVIEW_URL,
        "events": [event_to_json(e, notes_paths, notes_html_paths, notes_summary_links) for e in events],
    }


def error_payload(message: str) -> dict:
    return {
        "generated_at": datetime.now(TIMEZONE).isoformat(),
        "error": message,
        "current": None,
        "next": None,
        "meeting_new_url": MEETING_NEW_URL,
        "meeting_overview_url": MEETING_OVERVIEW_URL,
        "events": [],
    }


# --- Meeting-note writing ------------------------------------------------

def slugify(text: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    return slug or "untitled"


def yaml_str(value: str) -> str:
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def fetch_note_tabs(document_id: str, docs_service) -> dict:
    """The API-calling half of note-writing: pull the summary/detail tabs'
    text and tab-specific URLs. Kept separate from save_note_file() so a
    caller can time API-retrieval and disk-I/O separately.

    Matched positionally (tabs[0]/tabs[1]), not by exact title — Google
    names these differently depending on whether full transcription was
    enabled for the call: "Notes"/"Transcript" when it was, "Quick
    notes"/"Full notes" when it wasn't (confirmed directly: same-shaped
    doc, different tab titles, for two real meetings). Tab order is stable
    (summary first) even though the title isn't, so position is the
    reliable signal here, not title matching against an ever-growing list
    of Google's naming variants.
    """
    doc = docs_service.documents().get(
        documentId=document_id, includeTabsContent=True
    ).execute()

    tabs = doc.get("tabs", [])
    notes_tab = tabs[0] if len(tabs) > 0 else None
    transcript_tab = tabs[1] if len(tabs) > 1 else None

    return {
        "summary_text": extract_tab_text(notes_tab).strip() if notes_tab else "(no summary available)",
        "transcript_text": (
            extract_tab_text(transcript_tab).strip() if transcript_tab else "(no transcript available)"
        ),
        "summary_html": (
            extract_tab_html(notes_tab).strip() if notes_tab else "<p>(no summary available)</p>"
        ),
        "transcript_html": (
            extract_tab_html(transcript_tab).strip() if transcript_tab else "<p>(no transcript available)</p>"
        ),
        "notes_summary_link": (
            tab_url(document_id, notes_tab["tabProperties"]["tabId"]) if notes_tab else None
        ),
        "notes_transcript_link": (
            tab_url(document_id, transcript_tab["tabProperties"]["tabId"]) if transcript_tab else None
        ),
    }


def save_note_file(event: dict, tabs: dict) -> tuple[Path, Path] | tuple[None, None]:
    """The disk-writing half: render and write the Markdown file, plus an
    HTML sidecar (same stem, .html) for the bar widget's hover sidebar (see
    notes_html_path). Returns (None, None) for an all-day event (no
    meaningful meeting time to file it under) — shouldn't happen in practice
    since callers already skip those.
    """
    start_raw = event.get("start", {}).get("dateTime")
    if not start_raw:
        return None, None

    start_dt = datetime.fromisoformat(start_raw).astimezone(TIMEZONE)
    end_raw = event.get("end", {}).get("dateTime")
    end_dt = datetime.fromisoformat(end_raw).astimezone(TIMEZONE) if end_raw else None

    attendees = [a.get("email") for a in event.get("attendees", []) if a.get("email")]

    day_folder = MEETINGS_DIR / f"{start_dt:%Y-%m-%d}-{start_dt:%a}".lower()
    day_folder.mkdir(parents=True, exist_ok=True)
    note_path = day_folder / f"{start_dt:%H-%M}-{slugify(event.get('summary', ''))}.md"

    front_matter_lines = [
        "---",
        f"title: {yaml_str(event.get('summary', ''))}",
        f"date: {yaml_str(start_dt.date().isoformat())}",
        f"start: {yaml_str(start_dt.isoformat())}",
        f"end: {yaml_str(end_dt.isoformat()) if end_dt else 'null'}",
        f"calendar_link: {yaml_str(event.get('htmlLink', ''))}",
        f"meet_link: {yaml_str(event.get('hangoutLink', ''))}",
        f"notes_summary_link: {yaml_str(tabs['notes_summary_link']) if tabs['notes_summary_link'] else 'null'}",
        f"notes_transcript_link: {yaml_str(tabs['notes_transcript_link']) if tabs['notes_transcript_link'] else 'null'}",
    ]
    if attendees:
        front_matter_lines.append("attendees:")
        front_matter_lines.extend(f"  - {yaml_str(email)}" for email in attendees)
    front_matter_lines.append("---")

    body = (
        "\n".join(front_matter_lines)
        + "\n\n## Summary\n\n"
        + tabs["summary_text"]
        + "\n\n## Transcript\n\n"
        + tabs["transcript_text"]
        + "\n"
    )

    note_path.write_text(body)

    html_path = note_path.with_suffix(".html")
    html_body = (
        "<h2>Summary</h2>\n"
        + tabs["summary_html"]
        + "\n<h2>Transcript</h2>\n"
        + tabs["transcript_html"]
        + "\n"
    )
    html_path.write_text(html_body)

    return note_path, html_path


# --- Orchestration ------------------------------------------------------

def process_day(
    calendar_service,
    docs_service,
    day_start_hour: int = DEFAULT_DAY_START_HOUR,
    date_str: str | None = None,
    meeting_code: str | None = None,
) -> tuple[list[dict], list[dict], dict]:
    """Fetch a day's events (optionally narrowed to meeting_code), write a
    Markdown note for every event that has Gemini notes, and return
    (events, per-event results, timings). This always runs the note-writing
    side effect regardless of how the caller ends up presenting the
    result — `cli.py events` differs only in what it prints.
    """
    timings = {"api_seconds": 0.0, "disk_seconds": 0.0}

    day_start, day_end = day_bounds(day_start_hour, date_str)

    t0 = time.monotonic()
    events = fetch_calendar_events(calendar_service, day_start, day_end)
    timings["api_seconds"] += time.monotonic() - t0

    if meeting_code:
        events = [e for e in events if event_meeting_code(e) == meeting_code]

    results = []
    for event in events:
        event_id = event["id"]
        title = event.get("summary", "(untitled)")
        interval = format_interval(event)

        if is_all_day(event):
            results.append({"id": event_id, "title": title, "interval": interval, "status": "all day"})
            continue

        if not has_meeting(event):
            results.append({"id": event_id, "title": title, "interval": interval, "status": "no meeting"})
            continue

        document_id = gemini_notes_document_id(event)
        if not document_id:
            results.append({"id": event_id, "title": title, "interval": interval, "status": "no notes"})
            continue

        try:
            t0 = time.monotonic()
            tabs = fetch_note_tabs(document_id, docs_service)
            timings["api_seconds"] += time.monotonic() - t0

            t0 = time.monotonic()
            note_path, html_path = save_note_file(event, tabs)
            timings["disk_seconds"] += time.monotonic() - t0
        except Exception as e:
            results.append({"id": event_id, "title": title, "interval": interval, "status": f"failed: {e}"})
            continue

        results.append({
            "id": event_id, "title": title, "interval": interval, "status": "saved",
            "notes_path": str(note_path) if note_path else None,
            "notes_html_path": str(html_path) if html_path else None,
            "notes_summary_link": tabs["notes_summary_link"],
        })

    return events, results, timings
