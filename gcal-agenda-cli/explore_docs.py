"""One-off manual exploration: pull a specific tab (by title) out of a
multi-tab Google Doc via the tab-aware Docs API (documents.get with
includeTabsContent=True), instead of guessing at boundaries in Drive's
flattened plain-text export. Needs the documents.readonly scope and the
Docs API enabled on the project.

Usage: uv run explore_docs.py <document_id> [--tab "Transcript"]
"""

import argparse

from googleapiclient.discovery import build

from backend.auth import get_credentials
from backend.docs import extract_tab_text

PREVIEW_LINES = 15


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("document_id")
    parser.add_argument("--tab", default=None, help="Tab title to extract; omit to list all tabs")
    args = parser.parse_args()

    creds = get_credentials()
    docs_service = build("docs", "v1", credentials=creds)

    doc = docs_service.documents().get(
        documentId=args.document_id, includeTabsContent=True
    ).execute()

    print(f"title: {doc.get('title')}")

    tabs = doc.get("tabs", [])
    if not args.tab:
        for tab in tabs:
            props = tab.get("tabProperties", {})
            print(f"tab: id={props.get('tabId')} title={props.get('title')!r}")
        return

    match = next(
        (t for t in tabs if t.get("tabProperties", {}).get("title") == args.tab),
        None,
    )
    if not match:
        print(f"No tab titled {args.tab!r}. Available: "
              f"{[t.get('tabProperties', {}).get('title') for t in tabs]}")
        return

    text = extract_tab_text(match)
    print(f"--- {args.tab} tab, first {PREVIEW_LINES} lines ({len(text)} chars total) ---")
    for line in text.splitlines()[:PREVIEW_LINES]:
        print(line)


if __name__ == "__main__":
    main()
