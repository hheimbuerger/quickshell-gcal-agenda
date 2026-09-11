"""One-off manual exploration: try the Google Meet REST API (conferenceRecords,
transcripts, recordings) against a specific meeting (identified by its
meet.google.com code, from the Calendar event's hangoutLink), to see
whether it exposes anything beyond what the Calendar attachment (Gemini
notes doc) + Drive export already gave us.

Meeting codes get reused for recurring meetings, so --date disambiguates
which past occurrence to match (compares against the record's start date in
Europe/Berlin).

Usage: uv run explore_meet.py --meeting-code abc-defg-hij --date 2026-09-01
"""

import argparse
from datetime import datetime
from zoneinfo import ZoneInfo

from googleapiclient.discovery import build
from googleapiclient.errors import HttpError

from backend.auth import get_credentials

TIMEZONE = ZoneInfo("Europe/Berlin")
PREVIEW_LINES = 15


def preview_doc(drive_service, document_id: str) -> str:
    content = (
        drive_service.files()
        .export(fileId=document_id, mimeType="text/plain")
        .execute()
    )
    text = content.decode("utf-8") if isinstance(content, bytes) else content
    return "\n".join(text.splitlines()[:PREVIEW_LINES])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--meeting-code", required=True, help="e.g. abc-defg-hij, from the event's hangoutLink")
    parser.add_argument("--date", required=True, help="YYYY-MM-DD the meeting occurred on, to disambiguate recurring codes")
    args = parser.parse_args()

    creds = get_credentials()
    service = build("meet", "v2", credentials=creds)
    drive_service = build("drive", "v3", credentials=creds)

    # conferenceRecords.list's `filter` does the meeting-code + date-range
    # matching server-side (space.meeting_code + start_time/end_time), so
    # there's no need to list everything and filter client-side.
    day_start = datetime.strptime(args.date, "%Y-%m-%d").replace(tzinfo=TIMEZONE)
    day_end = day_start.replace(hour=23, minute=59, second=59)
    filter_expr = (
        f'space.meeting_code = "{args.meeting_code}" AND '
        f'start_time >= "{day_start.astimezone(ZoneInfo("UTC")).isoformat()}" AND '
        f'start_time <= "{day_end.astimezone(ZoneInfo("UTC")).isoformat()}"'
    )

    try:
        response = service.conferenceRecords().list(filter=filter_expr).execute()
    except HttpError as e:
        print(f"conferenceRecords.list failed: {e}")
        return

    records = response.get("conferenceRecords", [])
    if not records:
        print(f"No conference record found for meeting code {args.meeting_code} on {args.date}.")
        return

    match = records[0]
    print(f"--- Matched record for {args.meeting_code} on {args.date}: {match.get('name')} ---")

    try:
        transcripts = service.conferenceRecords().transcripts().list(parent=match["name"]).execute()
    except HttpError as e:
        print(f"transcripts.list failed: {e}")
        transcripts = {}

    transcript_list = transcripts.get("transcripts", [])
    if not transcript_list:
        print("transcripts: (none)")
    for transcript in transcript_list:
        print(f"transcript: {transcript.get('name')} state={transcript.get('state')}")
        docs_destination = transcript.get("docsDestination") or {}
        print(f"  docsDestination: {docs_destination}")

        document_ref = docs_destination.get("document")
        if document_ref:
            document_id = document_ref.rsplit("/", 1)[-1]
            print(f"  --- preview (first {PREVIEW_LINES} lines) ---")
            try:
                preview = preview_doc(drive_service, document_id)
            except Exception as e:
                preview = f"(failed to fetch: {e})"
            for line in preview.splitlines():
                print(f"  {line}")
            print("  --- end preview ---")

    try:
        recordings = service.conferenceRecords().recordings().list(parent=match["name"]).execute()
    except HttpError as e:
        print(f"recordings.list failed: {e}")
        recordings = {}

    recording_list = recordings.get("recordings", [])
    if not recording_list:
        print("recordings: (none)")
    for recording in recording_list:
        print(f"recording: {recording.get('name')} state={recording.get('state')}")
        print(f"  driveDestination: {recording.get('driveDestination')}")


if __name__ == "__main__":
    main()
