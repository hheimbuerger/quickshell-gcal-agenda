#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# ///
"""Parse gcalcli agenda TSV output for the Omarchy calendar-agenda bar plugin."""

import argparse
import csv
import io
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timedelta

DEFAULT_DAY_START_HOUR = 6
MEET_OVERVIEW_URL = "https://meet.google.com"
MEET_NEW_MEETING_URL = "https://meet.google.com/new"
CHROMIUM_MEETING_CLASS = "chromium-meeting"
CHROMIUM_MEETING_PROFILE_DIR = "~/.config/chromium-meeting-profile"


def add_day_start_hour_arg(subparser: argparse.ArgumentParser) -> None:
    subparser.add_argument(
        "--day-start-hour",
        type=int,
        default=DEFAULT_DAY_START_HOUR,
        choices=range(24),
        metavar="[0-23]",
        help=(
            "Hour your 'day' starts at (default: %(default)s). Before this hour, "
            "you're still considered in the previous day's window — e.g. with "
            "the default of 6, an 8am event doesn't appear until 6am, not at "
            "midnight."
        ),
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Parse gcalcli agenda TSV output for the calendar-agenda bar plugin.",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    events_parser = subparsers.add_parser("events", help="Print today's full agenda as JSON, for the bar plugin")
    events_parser.add_argument(
        "--name",
        help="Your name for 1-on-1 meeting title normalization (e.g., 'Alice'). If not specified, 1-on-1 renaming is disabled."
    )
    add_day_start_hour_arg(events_parser)

    next_meeting_parser = subparsers.add_parser("next-meeting-url", help="Print the conference URL for the current or next upcoming meeting")
    add_day_start_hour_arg(next_meeting_parser)

    open_meeting_parser = subparsers.add_parser("open-meeting-window", help="Open a meeting URL in a floating Chromium window")
    add_day_start_hour_arg(open_meeting_parser)
    open_meeting_target = open_meeting_parser.add_mutually_exclusive_group()
    open_meeting_target.add_argument("--url", help="URL to open (default: current/next meeting's conference URL, fallback: meet.google.com)")
    open_meeting_target.add_argument(
        "--new", action="store_true", dest="new_meeting",
        help="Start a new ad-hoc meeting, not tied to any calendar event"
    )
    open_meeting_target.add_argument(
        "--overview", action="store_true",
        help="Open the meeting provider's overview screen (recent meetings, join by code)"
    )

    return parser


def day_bounds(now: datetime, day_start_hour: int) -> tuple[datetime, datetime]:
    """The [start, end) window for 'today', where a day runs from day_start_hour
    to day_start_hour the next calendar day rather than midnight to midnight.
    Before day_start_hour, `now` is still within the *previous* day's window."""
    today_start = now.replace(hour=day_start_hour, minute=0, second=0, microsecond=0)
    start = today_start if now >= today_start else today_start - timedelta(days=1)
    return start, start + timedelta(days=1)


def fetch_agenda(start: datetime, end: datetime) -> str | None:
    try:
        result = subprocess.run(
            [
                "gcalcli", "agenda", "--tsv", "--nodeclined", "--military",
                start.strftime("%Y-%m-%d %H:%M"), end.strftime("%Y-%m-%d %H:%M"), "--details", "all",
            ],
            capture_output=True,
            text=True,
            timeout=20,
        )
    except subprocess.TimeoutExpired:
        print("gcalcli timed out", file=sys.stderr)
        return None
    if result.returncode != 0:
        print(f"gcalcli failed: {result.stderr}", file=sys.stderr)
        return None
    return result.stdout


def parse_agenda(tsv_text: str) -> list[dict]:
    reader = csv.DictReader(io.StringIO(tsv_text), delimiter="\t")
    events = []
    for row in reader:
        start_time = row.get("start_time", "").strip()
        end_time = row.get("end_time", "").strip()
        all_day = not start_time

        events.append({
            "id": row["id"],
            "title": row["title"],
            "start_date": row["start_date"],
            "start_time": start_time or None,
            "end_date": row["end_date"],
            "end_time": end_time or None,
            "all_day": all_day,
            "location": row.get("location", "").strip() or None,
            "description": row.get("description", "").strip() or None,
            "calendar": row.get("calendar", "").strip() or None,
            "email": row.get("email", "").strip() or None,
            "html_link": row.get("html_link", "").strip() or None,
            "hangout_link": row.get("hangout_link", "").strip() or None,
            "conference_uri": row.get("conference_uri", "").strip() or None,
        })
    return events


def normalize_title(title: str, one_on_one_pattern: re.Pattern | None = None) -> str:
    """Normalize meeting titles. If one_on_one_pattern is provided, rewrite 1-on-1 meetings."""
    if one_on_one_pattern and (m := one_on_one_pattern.match(title)):
        other = m.group("before") or m.group("after")
        return f"1-on-1 w/ {other}"
    return title


def build_one_on_one_pattern(name: str | None) -> re.Pattern | None:
    if not name:
        return None
    return re.compile(rf"^(?P<before>.+?) / {re.escape(name)}$|^{re.escape(name)} / (?P<after>.+?)$")


def parse_event_datetime(date_str: str, time_str: str) -> datetime:
    return datetime.strptime(f"{date_str} {time_str}", "%Y-%m-%d %H:%M")


def select_current_and_upcoming(timed_events: list[dict], now: datetime) -> tuple[dict | None, dict | None]:
    """Pick the in-progress and next timed event. Assumes timed_events is start-time ascending
    (gcalcli's own output order), so the first overlap found is the earliest-started one."""
    current = None
    upcoming = None
    for event in timed_events:
        start = parse_event_datetime(event["start_date"], event["start_time"])
        end = parse_event_datetime(event["end_date"], event["end_time"])
        if current is None and start <= now < end:
            current = event
        elif upcoming is None and start > now:
            upcoming = event
    return current, upcoming


def filter_to_window(events: list[dict], window_date: str) -> list[dict]:
    """Drop all-day events that don't cover window_date ("%Y-%m-%d", the calendar
    date this day-window's own 'today' refers to per day_bounds()). gcalcli's own
    agenda query treats an all-day event's start as local midnight and only
    excludes it once that midnight is >= the query's end time -- since our window
    end is day_start_hour *tomorrow* (not midnight), tomorrow's all-day events
    (e.g. a next-day working-location marker) slip through gcalcli's own filter
    and have to be dropped here instead. Timed events are unaffected; gcalcli's
    timeMin/timeMax already bound those correctly."""
    return [
        e for e in events
        if not e["all_day"] or (e["start_date"] <= window_date < e["end_date"])
    ]


def resolved_conference_uri(event: dict) -> str | None:
    return event.get("conference_uri") or event.get("hangout_link") or None


def get_next_meeting_url(events: list[dict], now: datetime) -> str | None:
    """Return the conference URL for the current or next upcoming meeting, or None."""
    timed_events = [e for e in events if not e["all_day"]]
    current, upcoming = select_current_and_upcoming(timed_events, now)
    event = current or upcoming
    return resolved_conference_uri(event) if event else None


def event_to_json(event: dict, one_on_one_pattern: re.Pattern | None) -> dict:
    raw_title = event["title"]
    if event["all_day"]:
        start = f"{event['start_date']}T00:00:00"
        end = f"{event['end_date']}T00:00:00"
    else:
        start = f"{event['start_date']}T{event['start_time']}:00"
        end = f"{event['end_date']}T{event['end_time']}:00"
    return {
        "id": event["id"],
        "title": normalize_title(raw_title, one_on_one_pattern),
        "raw_title": raw_title,
        "start": start,
        "end": end,
        "all_day": event["all_day"],
        "location": event["location"],
        "calendar": event["calendar"],
        "conference_uri": resolved_conference_uri(event),
        "html_link": event["html_link"],
    }


def cmd_events(events: list[dict], now: datetime, one_on_one_pattern: re.Pattern | None = None):
    timed_events = [e for e in events if not e["all_day"]]
    current, upcoming = select_current_and_upcoming(timed_events, now)
    now_str = now.strftime("%Y-%m-%dT%H:%M:%S")
    output = {
        "generated_at": now_str,
        "error": None,
        "now": now_str,
        "current": current["id"] if current else None,
        "next": upcoming["id"] if upcoming else None,
        "events": [event_to_json(e, one_on_one_pattern) for e in events],
    }
    print(json.dumps(output, ensure_ascii=False))


def events_error_json(now: datetime, error: str) -> str:
    now_str = now.strftime("%Y-%m-%dT%H:%M:%S")
    return json.dumps({
        "generated_at": now_str,
        "error": error,
        "now": now_str,
        "current": None,
        "next": None,
        "events": [],
    }, ensure_ascii=False)


def cmd_next_meeting_url(events: list[dict], now: datetime):
    url = get_next_meeting_url(events, now)
    if url:
        print(url)
    else:
        print("", file=sys.stderr)
        sys.exit(1)


def cmd_open_meeting_window(
    events: list[dict],
    now: datetime,
    url: str | None,
    new_meeting: bool = False,
    overview: bool = False,
):
    # Monitor placement, floating, and position are owned entirely by the
    # chromium-meeting Hyprland window rule in ~/.config/hypr/windows.lua —
    # dispatching a monitor/workspace switch here would race that rule and
    # sometimes lose (see PLUGIN-SPEC.md AG-21). This just launches the window.
    #
    # --new and --overview exist so the QML side never has to know a literal
    # meet.google.com URL — it asks for an intent ("start something new",
    # "show me the overview"), and this script (the sole owner of calendar/
    # meeting-provider knowledge) resolves that into an actual URL.
    if new_meeting:
        meeting_url = MEET_NEW_MEETING_URL
    elif overview:
        meeting_url = MEET_OVERVIEW_URL
    elif url is not None:
        meeting_url = url
    else:
        meeting_url = get_next_meeting_url(events, now)
        if not meeting_url:
            print(f"No meeting URL found, falling back to {MEET_OVERVIEW_URL}", file=sys.stderr)
            meeting_url = MEET_OVERVIEW_URL

    # Note: --class only works with --user-data-dir; persistent profile preserves login state
    meeting_profile = os.path.expanduser(CHROMIUM_MEETING_PROFILE_DIR)
    subprocess.Popen(
        [
            "chromium",
            f"--user-data-dir={meeting_profile}",
            f"--class={CHROMIUM_MEETING_CLASS}",
            "--new-window",
            meeting_url,
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def main(argv: list[str] | None = None):
    parser = build_parser()
    args = parser.parse_args(argv)

    now = datetime.now()

    # --new/--overview/--url open a fixed or caller-supplied URL — no
    # calendar data needed, so skip the ~1s gcalcli network round-trip
    # entirely rather than fetching an agenda nothing will use.
    if args.command == "open-meeting-window" and (args.new_meeting or args.overview or args.url is not None):
        cmd_open_meeting_window([], now, url=args.url, new_meeting=args.new_meeting, overview=args.overview)
        return

    start, end = day_bounds(now, args.day_start_hour)
    tsv_text = fetch_agenda(start, end)

    if tsv_text is None:
        if args.command == "events":
            print(events_error_json(now, "gcalcli failed or timed out"))
            sys.exit(0)
        sys.exit(1)

    events = parse_agenda(tsv_text)
    events = filter_to_window(events, start.strftime("%Y-%m-%d"))

    match args.command:
        case "events":
            one_on_one_pattern = build_one_on_one_pattern(args.name)
            cmd_events(events, now, one_on_one_pattern=one_on_one_pattern)
        case "next-meeting-url":
            cmd_next_meeting_url(events, now)
        case "open-meeting-window":
            cmd_open_meeting_window(
                events, now, url=args.url, new_meeting=args.new_meeting, overview=args.overview
            )


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        print(f"Unexpected error: {e}", file=sys.stderr)
        # "events" guarantees JSON + exit 0 (AG-D5) since the plugin polls it
        # on a timer and can't tolerate a crash taking the widget down with
        # it. Every other command just fails like a normal CLI tool.
        if "events" in sys.argv:
            print(events_error_json(datetime.now(), str(e)))
            sys.exit(0)
        sys.exit(1)
