# Day-browsing uses a sentinel, not a stored date, to represent "today"

The agenda popup's browsed day defaults to today and must survive the popup
being closed and reopened within the same shell session. Capturing that
default as a concrete date once (e.g. on first open) would go stale the
moment a real calendar day passes while the popup sits closed on that
default — reopening it later would silently show yesterday's agenda under a
"Today" label that no longer matches the wall clock.

Instead, the browsed day is a sentinel (no concrete date stored) whenever it
should track the real current day live, and only becomes a concrete date
once the user has explicitly navigated away from today. The "jump to today"
control resets the browsed day back to the sentinel, not to today's literal
date, so it keeps auto-tracking afterwards. A concrete date, once set, is
never auto-reset — it stays exactly what the user navigated to and simply
relabels itself over time (e.g. "Tomorrow" naturally becomes "Today" the
next day), which needs no special-case handling.
