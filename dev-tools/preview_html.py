#!/usr/bin/env python3
"""Headless preview of an HTML fragment exactly as the bar widget's hover
sidebar renders it (Text {textFormat: Text.RichText}, same font family/size/
width), without needing a running Quickshell session, an open popup, or a
human to hover anything and take a screenshot.

Renders via `qml6 -platform offscreen` + Item.grabToImage(). Embeds the HTML
directly as a JS string literal in a generated .qml file rather than loading
it at runtime — QML's XHR-for-local-files restriction otherwise silently
produces an empty document, with no error, which looks identical to "the
markup itself is empty" and wastes real debugging time telling the two apart.

Usage:
    uv run dev-tools/preview_html.py <html_file> <out_png>

Requires `qml6` on PATH (part of the qt6-declarative package). Then Read (or
otherwise view) <out_png> to inspect the result.
"""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

QML_TEMPLATE = """
import QtQuick
import QtQuick.Window

Window {{
    id: win
    width: 420
    height: 1100
    visible: true

    Item {{
        id: capture
        width: 400
        height: 1100

        Rectangle {{ anchors.fill: parent; color: "#0d1420" }}

        Flickable {{
            id: scroll
            anchors.fill: parent
            contentWidth: width
            contentHeight: col.y + col.implicitHeight + 10
            clip: true

            Column {{
                id: col
                x: 10
                y: 10
                width: scroll.width - 20
                spacing: 8

                Text {{
                    id: body
                    width: parent.width
                    textFormat: Text.RichText
                    wrapMode: Text.WordWrap
                    text: {html_literal}
                    color: "#c8d3e8"
                    font.family: "monospace"
                    font.pixelSize: 13
                }}
            }}
        }}
    }}

    Component.onCompleted: {{
        Qt.callLater(function() {{
            capture.grabToImage(function(result) {{
                result.saveToFile({out_literal})
                console.log("preview_html: wrote", {out_literal}, "contentHeight=", body.implicitHeight)
                Qt.callLater(Qt.quit)
            }})
        }})
    }}
}}
"""


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: preview_html.py <html_file> <out_png>", file=sys.stderr)
        return 1
    html_file, out_png = sys.argv[1], sys.argv[2]
    html = Path(html_file).read_text()
    out_png = str(Path(out_png).resolve())
    qml_src = QML_TEMPLATE.format(html_literal=json.dumps(html), out_literal=json.dumps(out_png))

    with tempfile.NamedTemporaryFile("w", suffix=".qml", delete=False) as f:
        f.write(qml_src)
        qml_path = f.name

    try:
        env = os.environ.copy()
        env["QT_QPA_PLATFORM"] = "offscreen"
        subprocess.run(["qml6", qml_path], env=env, timeout=15, check=True)
    finally:
        os.unlink(qml_path)

    print(f"wrote {out_png}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
