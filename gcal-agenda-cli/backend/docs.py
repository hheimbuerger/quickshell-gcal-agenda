"""Shared helpers for reading tab-aware Google Docs (Docs API v1,
documents.get with includeTabsContent=True).
"""


def find_tab(doc: dict, title: str) -> dict | None:
    return next(
        (t for t in doc.get("tabs", []) if t.get("tabProperties", {}).get("title") == title),
        None,
    )


def extract_tab_text(tab: dict) -> str:
    content = tab.get("documentTab", {}).get("body", {}).get("content", [])
    parts = []
    for element in content:
        paragraph = element.get("paragraph")
        if not paragraph:
            continue
        for elem in paragraph.get("elements", []):
            run = elem.get("textRun")
            if run:
                parts.append(run.get("content", ""))
    text = "".join(parts)
    # Docs represents a soft line break (shift+Enter, e.g. between a bold
    # heading and its paragraph) as a literal vertical-tab character rather
    # than ending the paragraph, so it doesn't come through as a newline.
    return text.replace("\x0b", "\n")


def tab_url(document_id: str, tab_id: str) -> str:
    return f"https://docs.google.com/document/d/{document_id}/edit?tab={tab_id}"
