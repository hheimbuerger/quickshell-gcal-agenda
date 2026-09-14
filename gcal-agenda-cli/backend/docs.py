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


def _bullet_glyph(bullet: dict, lists: dict) -> str | None:
    """The literal bullet character Docs would render for this paragraph, or
    None if the list has no explicit one — which is exactly how a Docs
    "checklist" (as opposed to a plain bulleted list) is encoded: confirmed
    directly against a real Gemini notes doc, where the ordinary "Discussion"
    bullets' list carries glyphSymbol "●", while the checklist-styled "Next
    steps" list has no glyphSymbol at all (glyphType GLYPH_TYPE_UNSPECIFIED,
    same as the plain list's OTHER nesting levels — glyphSymbol presence is
    the actual signal, not glyphType).
    """
    level_defs = lists.get(bullet.get("listId"), {}).get("listProperties", {}).get("nestingLevels", [])
    nesting_level = bullet.get("nestingLevel", 0)
    if nesting_level >= len(level_defs):
        return None
    return level_defs[nesting_level].get("glyphSymbol")



# Google Meet/Gemini appends a handful of product-nag paragraphs to a notes
# tab — "rate the new notes UI" (sometimes right after the "Summary"
# heading, before the actual content), "view the full notes"/"Tip: ..." and
# "you should review Gemini's notes for accuracy" (at the end), and a
# satisfaction survey (also at the end, but only on some docs — a meeting
# missing the survey link still gets the others). Matched by these known
# substrings rather than by position or a fixed count, since which ones
# appear, and where, isn't consistent from one document to the next —
# confirmed directly against two real notes docs, one with the opening
# survey-invite paragraph and one without, both with an end-of-tab "review
# Gemini's notes" paragraph but only one of the two also carrying the
# trailing satisfaction-survey paragraph.
_BOILERPLATE_MARKERS = (
    "rate the new quick notes tab",
    "view the full notes",
    "access your full notes from the left sidebar",
    "you should review gemini's notes",
    "how is the quality of",
)


def _is_boilerplate_block(block: dict) -> bool:
    text = "".join(r["text"] for r in block["runs"]).strip().lower()
    return any(marker in text for marker in _BOILERPLATE_MARKERS)


def _parse_tab_blocks(tab: dict) -> list[dict]:
    """Simplified structured extraction: each Docs API paragraph becomes one
    block — {"level": 1-6 or None, "bullet": bool, "checklist": bool,
    "glyph": str | None, "runs": [...]} — with Meet/Gemini's own boilerplate
    paragraphs (see _is_boilerplate_block) dropped before either renderer
    ever sees them, since both extract_tab_text and extract_tab_html work
    off this same block list."""
    content = tab.get("documentTab", {}).get("body", {}).get("content", [])
    lists = tab.get("documentTab", {}).get("lists", {})
    blocks = []
    for element in content:
        paragraph = element.get("paragraph")
        if not paragraph:
            continue
        runs = _parse_paragraph_runs(paragraph)
        if not "".join(r["text"] for r in runs).strip():
            continue
        style_type = paragraph.get("paragraphStyle", {}).get("namedStyleType", "")
        bullet = paragraph.get("bullet")
        glyph = _bullet_glyph(bullet, lists) if bullet else None
        block = {
            "level": HEADING_LEVEL.get(style_type),
            "bullet": bullet is not None,
            "checklist": bullet is not None and glyph is None,
            "glyph": glyph,
            "runs": runs,
        }
        if _is_boilerplate_block(block):
            continue
        blocks.append(block)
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
        # GFM task-list syntax for a genuine Docs checklist item, a plain
        # dash for an ordinary bullet — see _bullet_glyph for how that's told
        # apart. Left unchecked ("[ ]", never "[x]") since Docs doesn't
        # expose a checked/unchecked state through this API in the first
        # place, only that the item is checklist-styled at all.
        return ("- [ ] " if block["checklist"] else "- ") + text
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


def _block_html(block: dict, is_last_of_run: bool = False) -> str:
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
        margin_bottom = "10px" if is_last_of_run else "4px"
        # An open box, not a checkmark: the paragraph structure carries no
        # checked/unchecked field anywhere (confirmed directly — dumped a
        # full raw "Next steps" paragraph, nothing beyond listId/textStyle),
        # and these are freshly-generated suggestions, not an interactive
        # checklist state the user has acted on — a checkmark would claim
        # completion that was never actually determined.
        marker = "&#x2610;" if block["checklist"] else _html.escape(block["glyph"] or "•")
        return f'<p style="margin:0 0 {margin_bottom} 0; padding-left:20px;">{marker}&nbsp; {inner}</p>'
    return f'<p style="margin:0 0 10px 0;">{inner}</p>'


def extract_tab_html(tab: dict) -> str:
    # Not native <ul>/<li> — rendered manually so the checkmark-vs-plain-
    # bullet choice above (see _bullet_glyph) has somewhere to go; also
    # sidesteps relying on Qt's rich-text engine supporting <ul>
    # list-style-type overrides at all. A manual
    # checkmark-prefixed <p> also sidesteps relying on Qt's rich-text engine
    # supporting <ul> list-style-type overrides at all.
    blocks = _parse_tab_blocks(tab)
    parts = []
    for i, block in enumerate(blocks):
        is_last_of_run = block["bullet"] and (i + 1 >= len(blocks) or not blocks[i + 1]["bullet"])
        parts.append(_block_html(block, is_last_of_run))
    return "".join(parts)


def tab_url(document_id: str, tab_id: str) -> str:
    return f"https://docs.google.com/document/d/{document_id}/edit?tab={tab_id}"
