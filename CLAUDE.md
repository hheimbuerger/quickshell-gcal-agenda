# quickshell-gcal-agenda (de.heimbuerger.quickshell-gcal-agenda)

This repo holds two independent projects. Design/architecture/requirements live in each one's own spec, not here — this file is for instructions to whoever (agent or human) is about to edit code, not a second copy of the design.

- **`gcal-agenda-cli/`** — a `uv` Python project with direct Google Calendar/Drive/Docs/Meet API access. Independently runnable from a terminal. See its `CLI-SPEC.md`.
- **`de.heimbuerger.quickshell-gcal-agenda/`** — the Omarchy 4 (Quickshell) bar-widget plugin (`manifest.json`, `BarWidget.qml`, `Panel.qml`). See its `PLUGIN-SPEC.md` and `README.md`. This directory *is* the plugin source — it's symlinked from `~/.config/omarchy/plugins/de.heimbuerger.quickshell-gcal-agenda`, not copied there (see that README's § Installation for why a plain `cd ..` in the plugin's fetch commands would break, and § uv and the login-shell PATH for why those commands need `bash -lc`).

`CONTEXT.md` is the shared glossary for terms spanning both projects. `docs/adr/` holds cross-cutting architectural decisions with real trade-offs. Read the relevant spec before changing behavior in either project; update it as part of the same change rather than letting it drift.

## Verifying a plugin QML change

Always do a full `omarchy restart shell` after editing anything under `de.heimbuerger.quickshell-gcal-agenda/`, then verify behaviorally. `omarchy-shell shell rescanPlugins` is a confirmed upstream stale-component-cache bug, not a faster alternative — see that project's `README.md` § Troubleshooting for the root cause and upstream issue links. Don't trust a clean `journalctl` as proof an edit applied; a stale reload logs nothing wrong either.
