"""Shared OAuth helper for direct Google Calendar/Drive/Meet API access.

One-time setup: download an OAuth client ("Desktop app" type) from the
Google Cloud Console as `client_secret.json` in the google-api/ directory,
then run `uv run cli.py auth` to authorize and cache a token. Other modules
import `get_credentials()` to reuse that token, refreshing it silently once
it expires.
"""

import json
from pathlib import Path

from google.auth.transport.requests import Request
from google.oauth2.credentials import Credentials
from google_auth_oauthlib.flow import InstalledAppFlow

SCOPES = [
    "https://www.googleapis.com/auth/calendar.readonly",
    "https://www.googleapis.com/auth/drive.readonly",
    "https://www.googleapis.com/auth/meetings.space.readonly",
    "https://www.googleapis.com/auth/documents.readonly",
]

PROJECT_DIR = Path(__file__).parent.parent
CLIENT_SECRET_FILE = PROJECT_DIR / "client_secret.json"
TOKEN_FILE = PROJECT_DIR / "token.json"


def get_credentials() -> Credentials:
    creds = None
    if TOKEN_FILE.exists():
        # Passing SCOPES straight to from_authorized_user_file would stamp
        # creds.scopes with our *desired* scopes regardless of what the
        # token actually holds, masking a stale token. Check the file's own
        # recorded scopes first — refreshing a token only reissues an
        # access token for the scopes it was originally consented for, it
        # never grants newly-added ones — and force a fresh consent if
        # SCOPES has grown since this token was minted.
        info = json.loads(TOKEN_FILE.read_text())
        if set(SCOPES) <= set(info.get("scopes", [])):
            creds = Credentials.from_authorized_user_info(info, SCOPES)

    if creds and creds.expired and creds.refresh_token:
        creds.refresh(Request())

    if not creds or not creds.valid:
        if not CLIENT_SECRET_FILE.exists():
            raise SystemExit(
                f"Missing {CLIENT_SECRET_FILE}. Download an OAuth client "
                "(Desktop app type) from the Google Cloud Console and save "
                "it there."
            )
        flow = InstalledAppFlow.from_client_secrets_file(
            str(CLIENT_SECRET_FILE), SCOPES
        )
        creds = flow.run_local_server(port=0)

    TOKEN_FILE.write_text(creds.to_json())
    return creds
