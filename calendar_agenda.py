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
import os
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
    subparsers = parser.add_subparsers(dest="command", required=True)

    status_parser = subparsers.add_parser("status", help="Render current/next meeting as waybar module")
    status_parser.add_argument("--json", action="store_true", help="Output as waybar JSON")
    status_parser.add_argument(
        "--name",
        help="Your name for 1-on-1 meeting title normalization (e.g., 'Alice'). If not specified, 1-on-1 renaming is disabled."
    )
    status_parser.add_argument(
        "--starting-soon-minutes",
        type=int,
        default=5,
        help="Minutes threshold for 'starting-soon' CSS class (default: 5)"
    )

    subparsers.add_parser("next-meeting-url", help="Print the conference URL for the next meeting")

    open_meeting_parser = subparsers.add_parser("open-meeting-window", help="Open meeting URL in Chromium")
    open_meeting_parser.add_argument("--float", action="store_true", dest="use_float", help="Open as floating window")
    open_meeting_parser.add_argument("--url", help="URL to open (default: next meeting's conference URL, fallback: meet.google.com)")

    return parser


def fetch_agenda() -> str | None:
    try:
        result = subprocess.run(
            [
                "gcalcli", "agenda", "--tsv", "--nodeclined", "--military",
                "now", END_OF_DAY, "--details", "all",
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


def get_next_meeting_url(events: list[dict], now: datetime) -> str | None:
    """Return the conference URL for the current or next upcoming meeting, or None."""
    timed_events = [e for e in events if not e["all_day"]]
    for event in timed_events:
        start = parse_event_datetime(event["start_date"], event["start_time"])
        end = parse_event_datetime(event["end_date"], event["end_time"])
        if start <= now < end or start > now:
            return event.get("conference_uri") or event.get("hangout_link") or None
    return None


def cmd_status(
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

        if upcoming:
            classes.append("has-next")
            start = parse_event_datetime(upcoming["start_date"], upcoming["start_time"])
            minutes_until = (start - now).total_seconds() / 60
            if minutes_until <= starting_soon_minutes:
                classes.append("starting-soon")
            until = format_relative_until(start - now)
            title = normalize_title(upcoming["title"], one_on_one_pattern)
            text_parts.append(f"{html_escape(title)} <span foreground='#888888'>[in {until}]</span>")

        if not text_parts:
            classes.append("free")
            text_parts.append("No more meetings")

        remaining_events = sorted(
            (e for e in timed_events if parse_event_datetime(e["end_date"], e["end_time"]) > now),
            key=lambda e: parse_event_datetime(e["start_date"], e["start_time"]),
        )
        if remaining_events:
            for e in remaining_events:
                title = normalize_title(e["title"], one_on_one_pattern)
                tooltip_parts.append(f"{e['start_time']} - {e['end_time']}: {title}")
        else:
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
    url = get_next_meeting_url(events, now)
    if url:
        print(url)
    else:
        print("", file=sys.stderr)
        sys.exit(1)


def cmd_open_meeting_window(events: list[dict], now: datetime, use_float: bool, url: str | None):
    # Determine URL to open
    if url is not None:
        meeting_url = url
    else:
        meeting_url = get_next_meeting_url(events, now)
        if not meeting_url:
            print("No meeting URL found, falling back to meet.google.com", file=sys.stderr)
            meeting_url = "https://meet.google.com"

    # Priority order of monitors: prefer external monitors, laptop as last resort
    monitor_priority = ["DP-1", "DP-2", "eDP-1"]

    # Get all monitors
    monitors_result = subprocess.run(["hyprctl", "monitors", "-j"], capture_output=True, text=True)
    monitors = json.loads(monitors_result.stdout)
    monitor_names = {m["name"] for m in monitors}

    # Find first available monitor from priority list
    active_monitor_name = next((m for m in monitor_priority if m in monitor_names), None)
    if not active_monitor_name:
        active_monitor_name = next((m["name"] for m in monitors if m.get("focused")), None)

    monitor_info = next(m for m in monitors if m["name"] == active_monitor_name)
    active_workspace = monitor_info["activeWorkspace"]["id"]

    # Focus the target monitor's workspace so Chromium opens there
    subprocess.run(["hyprctl", "dispatch", "workspace", str(active_workspace)])

    if not use_float:
        subprocess.run(["hyprctl", "dispatch", "layoutmsg", "preselect right"])

    # Launch Chromium with meeting URL
    # Note: --class only works with --user-data-dir; persistent profile preserves login state
    meeting_profile = os.path.expanduser("~/.config/chromium-meeting-profile")
    subprocess.Popen(
        ["chromium", f"--user-data-dir={meeting_profile}", "--class=chromium-meeting", "--new-window", meeting_url],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    # Float mode: positioning is handled by the Hyprland window rule for chromium-meeting


def main(argv: list[str] | None = None):
    parser = build_parser()
    args = parser.parse_args(argv)

    tsv_text = fetch_agenda()

    if tsv_text is None:
        if args.command == "status":
            if args.json:
                print(json.dumps({"text": "Couldn't load agenda", "tooltip": "gcalcli failed", "class": ["error"]}))
            else:
                print("Couldn't load agenda")
            sys.exit(0)
        sys.exit(1)

    events = parse_agenda(tsv_text)

    now = datetime.now()

    match args.command:
        case "status":
            one_on_one_pattern = None
            if args.name:
                one_on_one_pattern = re.compile(
                    rf"^(?P<before>.+?) / {re.escape(args.name)}$|^{re.escape(args.name)} / (?P<after>.+?)$"
                )
            cmd_status(
                events,
                now,
                as_json=args.json,
                one_on_one_pattern=one_on_one_pattern,
                starting_soon_minutes=args.starting_soon_minutes,
            )
        case "next-meeting-url":
            cmd_next_meeting_url(events, now)
        case "open-meeting-window":
            cmd_open_meeting_window(events, now, use_float=args.use_float, url=args.url)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        print(f"Unexpected error: {e}", file=sys.stderr)
        print(json.dumps({"text": "Couldn't load agenda", "tooltip": str(e), "class": ["error"]}))
        sys.exit(0)
