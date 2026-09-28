# quickshell-gcal-agenda (de.heimbuerger.quickshell-gcal-agenda)

This repo holds two independent projects. Design/architecture/requirements live in each one's own spec, not here — this file is for instructions to whoever (agent or human) is about to edit code, not a second copy of the design.

- **`gcal-agenda-cli/`** — a `uv` Python project with direct Google Calendar/Drive/Docs/Meet API access. Independently runnable from a terminal. See its `CLI-SPEC.md`.
- **`de.heimbuerger.quickshell-gcal-agenda/`** — the Omarchy 4 (Quickshell) bar-widget plugin (`manifest.json`, `BarWidget.qml`, `Panel.qml`). See its `PLUGIN-SPEC.md` and `README.md`. This directory *is* the plugin source — it's symlinked from `~/.config/omarchy/plugins/de.heimbuerger.quickshell-gcal-agenda`, not copied there (see that README's § Installation for why a plain `cd ..` in the plugin's fetch commands would break, and § uv and the login-shell PATH for why those commands need `bash -lc`).

`CONTEXT.md` is the shared glossary for terms spanning both projects. `docs/adr/` holds cross-cutting architectural decisions with real trade-offs. Read the relevant spec before changing behavior in either project; update it as part of the same change rather than letting it drift.

## Verifying a plugin QML change

After editing anything under `de.heimbuerger.quickshell-gcal-agenda/`, run `omarchy restart shell` yourself as part of finishing the change — don't just tell the user to do it — then verify behaviorally. `omarchy-shell shell rescanPlugins` is a confirmed upstream stale-component-cache bug, not a faster alternative — see that project's `README.md` § Troubleshooting for the root cause and upstream issue links. Don't trust a clean `journalctl` as proof an edit applied; a stale reload logs nothing wrong either.

## Working on the meeting-notes sidebar

The sidebar needs an event that actually has Gemini notes, which a real calendar rarely has when you want one. The `devFakeNoteEvents` plugin setting appends three synthetic events spanning "now", reading the checked-in fixtures in `de.heimbuerger.quickshell-gcal-agenda/dev-fixtures/` through the real hover → `notes_html_path` → `cat` → `Text.RichText` path. Turn it on at the start of such a session and **off again at the end** — it's off by default and a normal install should never see those rows:

```bash
omarchy bar set de.heimbuerger.quickshell-gcal-agenda devFakeNoteEvents true --json   # ...and `false` when done
omarchy restart shell
```

**`--json` is not optional here.** Without it, `omarchy bar set` writes the value as a JSON *string* (`jq -cn --arg`), and the widget's `=== true` check — the same one every stock Omarchy widget uses — never fires, so the switch silently does nothing. This applies to every boolean setting, `skipWeekends` included.

The three cover the cases the sidebar renders differently: long content that has to scroll (`notes-long.html`), a one-line summary far shorter than the sidebar (`notes-short.html`), and a path to `notes-missing.html`, which deliberately does not exist — that's `extractSummarySection()`'s "(no summary found)" fallback, the same state a real event shows while Gemini notes are still generating. Never create that third file. The fixtures are checked in rather than written to a temp dir specifically so the switch works the moment it's flipped; if you need different content, edit them (only the `<h2>Summary</h2>` section is read).
