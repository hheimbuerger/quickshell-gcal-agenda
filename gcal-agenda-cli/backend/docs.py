"""Shared helpers for reading tab-aware Google Docs (Docs API v1,
documents.get with includeTabsContent=True).

The Docs API never hands back Markdown or HTML — it hands back a structured
paragraph tree (namedStyleType for headings, textStyle.bold, paragraph.bullet,
textStyle.link.url). `_parse_tab_blocks` below is a one-time, simplified
flattening of that tree into blocks (heading level / bullet / plain, each with
its runs of text/bold/link); `extract_tab_text` and `extract_tab_html` are two
independent renderers over that same block list, emitting Markdown syntax and
inline-styled HTML respectively.
"""

import html as _html


def find_tab(doc: dict, title: str) -> dict | None:
    return next(
        (t for t in doc.get("tabs", []) if t.get("tabProperties", {}).get("title") == title),
        None,
    )


HEADING_LEVEL = {
    "TITLE": 1,
    "SUBTITLE": 2,
    "HEADING_1": 1,
    "HEADING_2": 2,
    "HEADING_3": 3,
    "HEADING_4": 4,
    "HEADING_5": 5,
    "HEADING_6": 6,
}


def _parse_paragraph_runs(paragraph: dict) -> list[dict]:
    """One run per textRun/person element: {"text", "bold", "link"}. Docs
    represents a soft line break (shift+Enter, e.g. between a bold heading
    and its paragraph) as a literal vertical-tab character within a run
    rather than ending the paragraph — kept as "\\n" here, not stripped, so
    both renderers can decide how to handle it.
    """
    runs = []
    for elem in paragraph.get("elements", []):
        if "textRun" in elem:
            run = elem["textRun"]
            text = run.get("content", "").replace("\x0b", "\n")
            runs.append({
                "text": text,
                "bold": bool(run.get("textStyle", {}).get("bold")),
                "link": run.get("textStyle", {}).get("link", {}).get("url"),
            })
        elif "person" in elem:
            name = elem["person"].get("personProperties", {}).get("name", "")
            if name:
                runs.append({"text": name, "bold": False, "link": None})
    return runs


def _parse_tab_blocks(tab: dict) -> list[dict]:
    """Simplified structured extraction: each Docs API paragraph becomes one
    block — {"level": 1-6 or None, "bullet": bool, "runs": [...]}."""
    content = tab.get("documentTab", {}).get("body", {}).get("content", [])
    blocks = []
    for element in content:
        paragraph = element.get("paragraph")
        if not paragraph:
            continue
        runs = _parse_paragraph_runs(paragraph)
        if not "".join(r["text"] for r in runs).strip():
            continue
        style_type = paragraph.get("paragraphStyle", {}).get("namedStyleType", "")
        blocks.append({
            "level": HEADING_LEVEL.get(style_type),
            "bullet": paragraph.get("bullet") is not None,
            "runs": runs,
        })
    return blocks


# --- Markdown rendering ---------------------------------------------------

def _run_markdown(run: dict) -> str:
    text = run["text"]
    core = text.strip("\n")
    if not core:
        return text
    lead = text[: len(text) - len(text.lstrip("\n"))]
    trail = text[len(text.rstrip("\n")):]
    if run["bold"]:
        core = f"**{core}**"
    if run["link"]:
        core = f"[{core}]({run['link']})"
    return lead + core + trail


def _block_markdown(block: dict) -> str:
    text = "".join(_run_markdown(r) for r in block["runs"]).strip()
    if block["level"]:
        return "#" * block["level"] + " " + text
    if block["bullet"]:
        return "- " + text
    return text


def extract_tab_text(tab: dict) -> str:
    blocks = _parse_tab_blocks(tab)
    lines = []
    for i, block in enumerate(blocks):
        if i > 0:
            # Consecutive bullets stay adjacent (one Markdown list);
            # everything else gets a blank-line paragraph break, since a
            # lone newline is insignificant whitespace in Markdown and
            # would otherwise merge separate paragraphs/headings together.
            lines.append("\n" if block["bullet"] and blocks[i - 1]["bullet"] else "\n\n")
        lines.append(_block_markdown(block))
    return "".join(lines)


# --- HTML rendering ---------------------------------------------------
#
# Exists because Qt's QML Text.MarkdownText renders headings/paragraphs with
# zero block-level margins (confirmed: QTextBlockFormat margins default to
# 0.0, and Qt's Markdown importer doesn't preserve which block came from
# which Markdown element, so a stylesheet can't retroactively attach —
# QTBUG-75662). Inline style="..." attributes bypass that entirely since
# QTextHtmlParser reads them directly, so this renders the same block list
# as HTML with inline margins instead, for `textFormat: Text.RichText`.

def _run_html(run: dict) -> str:
    text = _html.escape(run["text"]).replace("\n", "<br>")
    if not text.strip():
        return text
    if run["link"]:
        text = f'<a href="{_html.escape(run["link"], quote=True)}">{text}</a>'
    if run["bold"]:
        text = f"<b>{text}</b>"
    return text


def _block_html(block: dict) -> str:
    inner = "".join(_run_html(r) for r in block["runs"])
    # Docs terminates a paragraph's last run with a trailing "\n" (the same
    # one Markdown's final block-level .strip() absorbs) — without an
    # equivalent trim here it'd survive the \n -> <br> conversion above as a
    # stray trailing (or, symmetrically, leading) line break in every block.
    while inner.endswith("<br>"):
        inner = inner[:-4]
    while inner.startswith("<br>"):
        inner = inner[4:]
    if block["level"]:
        n = block["level"]
        margin_top = "18px" if n <= 2 else "12px"
        return f'<h{n} style="margin:{margin_top} 0 6px 0;">{inner}</h{n}>'
    if block["bullet"]:
        return f'<li style="margin-bottom:4px;">{inner}</li>'
    return f'<p style="margin:0 0 10px 0;">{inner}</p>'


def extract_tab_html(tab: dict) -> str:
    blocks = _parse_tab_blocks(tab)
    parts = []
    in_list = False
    for block in blocks:
        if block["bullet"] and not in_list:
            parts.append('<ul style="margin:0 0 10px 0; padding-left:20px;">')
            in_list = True
        elif not block["bullet"] and in_list:
            parts.append("</ul>")
            in_list = False
        parts.append(_block_html(block))
    if in_list:
        parts.append("</ul>")
    return "".join(parts)


def tab_url(document_id: str, tab_id: str) -> str:
    return f"https://docs.google.com/document/d/{document_id}/edit?tab={tab_id}"
