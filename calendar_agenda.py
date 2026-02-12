#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# ///
"""Parse gcalcli agenda TSV output for use in waybar."""

import argparse
import csv
from html import escape as html_escape
import io
import json
import re
import subprocess
import sys
from datetime import datetime, timedelta


SEPARATOR = " ★ "
END_OF_DAY = "23:59"


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Parse gcalcli agenda TSV output for use in waybar.",
    )
    parser.add_argument("--json", action="store_true", help="Output as waybar JSON")
    parser.add_argument(
        "--name",
        help="Your name for 1-on-1 meeting title normalization (e.g., 'Alice'). If not specified, 1-on-1 renaming is disabled."
    )
    parser.add_argument(
        "--starting-soon-minutes",
        type=int,
        default=5,
        help="Minutes threshold for 'starting-soon' CSS class (default: 5)"
    )
    subparsers = parser.add_subparsers(dest="command", required=True)
    subparsers.add_parser("next", help="Show current and/or next meeting")
    subparsers.add_parser("next-meeting-url", help="Print the conference URL for the next meeting")
    return parser


def fetch_agenda() -> str:
    result = subprocess.run(
        [
            "gcalcli", "agenda", "--tsv", "--nodeclined", "--military",
            "now", END_OF_DAY, "--details", "all",
        ],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        print(f"gcalcli failed: {result.stderr}", file=sys.stderr)
        sys.exit(1)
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


def parse_event_datetime(date_str: str, time_str: str) -> datetime:
    return datetime.strptime(f"{date_str} {time_str}", "%Y-%m-%d %H:%M")


def format_relative_until(delta: timedelta) -> str:
    """Format time until a future event (HH:MMh format)."""
    total_minutes = int(delta.total_seconds()) // 60
    hours, minutes = divmod(total_minutes, 60)
    return f"{hours:02d}:{minutes:02d}h"


def format_relative_remaining(delta: timedelta) -> str:
    """Format time remaining in current event (Nm format)."""
    total_minutes = int(delta.total_seconds()) // 60
    return f"{total_minutes}m"


def cmd_next(
    events: list[dict],
    now: datetime,
    as_json: bool = False,
    one_on_one_pattern: re.Pattern | None = None,
    starting_soon_minutes: int = 5,
):
    timed_events = [e for e in events if not e["all_day"]]

    current = None
    upcoming = None

    for event in timed_events:
        start = parse_event_datetime(event["start_date"], event["start_time"])
        end = parse_event_datetime(event["end_date"], event["end_time"])

        if start <= now < end:
            current = event
        elif start > now and upcoming is None:
            upcoming = event

    if as_json:
        classes = []
        text_parts = []
        tooltip_parts = []

        if current:
            classes.append("in-meeting")
            end = parse_event_datetime(current["end_date"], current["end_time"])
            remaining = format_relative_remaining(end - now)
            title = normalize_title(current["title"], one_on_one_pattern)
            text_parts.append(f"{html_escape(title)} <span foreground='#888888'>[{remaining} remaining]</span>")
            tooltip_parts.append(f"Now: {title} (ends {current['end_time']})")

        if upcoming:
            classes.append("has-next")
            start = parse_event_datetime(upcoming["start_date"], upcoming["start_time"])
            minutes_until = (start - now).total_seconds() / 60
            if minutes_until <= starting_soon_minutes:
                classes.append("starting-soon")
            until = format_relative_until(start - now)
            title = normalize_title(upcoming["title"], one_on_one_pattern)
            text_parts.append(f"{html_escape(title)} <span foreground='#888888'>[in {until}]</span>")
            tooltip_parts.append(f"Next: {title} [starts {upcoming['start_time']}]")

        if not text_parts:
            classes.append("free")
            text_parts.append("No more meetings")
            tooltip_parts.append("No more meetings today.")

        output = {
            "text": SEPARATOR.join(text_parts),
            "tooltip": "\n".join(tooltip_parts),
            "class": classes,
        }
        print(json.dumps(output, ensure_ascii=False))
    else:
        parts = []

        if current:
            end = parse_event_datetime(current["end_date"], current["end_time"])
            remaining = format_relative_remaining(end - now)
            title = normalize_title(current["title"], one_on_one_pattern)
            parts.append(f"{title} ({remaining} remaining)")

        if upcoming:
            start = parse_event_datetime(upcoming["start_date"], upcoming["start_time"])
            until = format_relative_until(start - now)
            title = normalize_title(upcoming["title"], one_on_one_pattern)
            parts.append(f"{title} (in {until})")

        if parts:
            print(SEPARATOR.join(parts))
        else:
            print("No more meetings today.")


def cmd_next_meeting_url(events: list[dict], now: datetime):
    timed_events = [e for e in events if not e["all_day"]]

    # Find next upcoming meeting or current meeting
    for event in timed_events:
        start = parse_event_datetime(event["start_date"], event["start_time"])
        end = parse_event_datetime(event["end_date"], event["end_time"])

        if start <= now < end or start > now:
            # Current or upcoming meeting - return its conference URL
            url = event.get("conference_uri") or event.get("hangout_link")
            if url:
                print(url)
                return
            else:
                print("", file=sys.stderr)
                sys.exit(1)

    # No meetings found
    print("", file=sys.stderr)
    sys.exit(1)


def main(argv: list[str] | None = None):
    parser = build_parser()
    args = parser.parse_args(argv)

    tsv_text = fetch_agenda()
    events = parse_agenda(tsv_text)

    now = datetime.now()

    # Build 1-on-1 regex pattern if name is provided
    one_on_one_pattern = None
    if args.name:
        one_on_one_pattern = re.compile(
            rf"^(?P<before>.+?) / {re.escape(args.name)}$|^{re.escape(args.name)} / (?P<after>.+?)$"
        )

    match args.command:
        case "next":
            cmd_next(
                events,
                now,
                as_json=args.json,
                one_on_one_pattern=one_on_one_pattern,
                starting_soon_minutes=args.starting_soon_minutes,
            )
        case "next-meeting-url":
            cmd_next_meeting_url(events, now)


if __name__ == "__main__":
    main()
