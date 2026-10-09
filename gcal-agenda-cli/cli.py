"""Reusable CLI for the direct Google Calendar/Drive/Docs/Meet API tooling.
All the real work lives in backend/ — this just wires argparse to it.

Usage:
    uv run cli.py auth
    uv run cli.py events                                   # today, plain text
    uv run cli.py events --json                             # today, bar-widget JSON contract
    uv run cli.py events --date 2026-09-01                  # a specific day, plain text
    uv run cli.py events --meeting-code abc-defg-hij --date 2026-09-01

`events` always writes a Markdown note (see backend/calendar.py) for every
matching event that has a "Notes by Gemini" attachment, regardless of
--json — the JSON/text choice only affects what's printed to stdout.
"""

import argparse
import json
import sys

from googleapiclient.discovery import build

from backend import calendar as calendar_backend
from backend.auth import get_credentials, TOKEN_FILE


def cmd_auth(_args) -> int:
    get_credentials()
    print(f"Authorized. Token saved to {TOKEN_FILE}")
    return 0


def cmd_events(args) -> int:
    creds = get_credentials()
    calendar_service = build("calendar", "v3", credentials=creds)
    docs_service = build("docs", "v1", credentials=creds)

    events, results, timings = calendar_backend.process_day(
        calendar_service,
        docs_service,
        day_start_hour=args.day_start_hour,
        date_str=args.date,
        meeting_code=args.meeting_code,
    )

    if args.json:
        notes_paths = {r["id"]: r["notes_path"] for r in results if r.get("notes_path")}
        notes_html_paths = {r["id"]: r["notes_html_path"] for r in results if r.get("notes_html_path")}
        notes_summary_links = {r["id"]: r["notes_summary_link"] for r in results if r.get("notes_summary_link")}
        payload = calendar_backend.build_events_payload(events, notes_paths, notes_html_paths, notes_summary_links)
        print(json.dumps(payload, ensure_ascii=False))
        return 0

    if not results:
        print("No matching events.")

    declined_ids = {e["id"] for e in events if calendar_backend.is_declined(e)}
    for r in results:
        tags = [] if r["status"] == "saved" else [r["status"]]
        if r["id"] in declined_ids:
            tags.append("declined")
        suffix = f" [{', '.join(tags)}]" if tags else ""
        print(f"{r['interval']}: {r['title']}{suffix}")
    print(f"api: {timings['api_seconds']:.3f}s  disk: {timings['disk_seconds']:.3f}s")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(prog="cli.py", description="Google Calendar/Meet notes tooling")
    subparsers = parser.add_subparsers(dest="command", required=True)

    subparsers.add_parser("auth", help="Run the OAuth consent flow and cache a token")

    events_parser = subparsers.add_parser(
        "events", help="Fetch a day's events, write Gemini meeting notes, print a summary"
    )
    events_parser.add_argument("--date", help="YYYY-MM-DD, defaults to today")
    events_parser.add_argument(
        "--meeting-code", help="e.g. abc-defg-hij, from the event's Meet link — narrows to matching events"
    )
    events_parser.add_argument(
        "--day-start-hour", type=int, default=calendar_backend.DEFAULT_DAY_START_HOUR, choices=range(24),
        metavar="[0-23]", help="Hour your 'day' starts at, when --date is omitted (default: %(default)s)",
    )
    events_parser.add_argument(
        "--json", action="store_true", help="Print the full bar-widget JSON contract instead of plain text"
    )

    args = parser.parse_args()

    if args.command == "auth":
        return cmd_auth(args)

    if args.json:
        # The widget polls this on a timer and can't tolerate a crash taking
        # it down — always emit valid JSON and exit 0 (CLI-SPEC.md AG-D5).
        try:
            return cmd_events(args)
        except Exception as e:
            print(json.dumps(calendar_backend.error_payload(str(e)), ensure_ascii=False))
            return 0

    return cmd_events(args)


if __name__ == "__main__":
    sys.exit(main())
