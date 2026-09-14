# Browsed-day data is never cached

A browsed day's agenda is fetched fresh every time it needs to be shown —
on every arrow click, and again if the popup is closed and reopened while
parked on that day. Nothing fetched for a non-today day is kept around and
reused across navigations or across a popup close/reopen.

The alternative — caching a browsed day's payload so revisiting it is
instant — would need an invalidation story (a past day's notes or a
future day's events can still change after being viewed once), which adds
real complexity for a day-agenda popup that's opened briefly and
infrequently. Always refetching keeps the model simple and guarantees the
displayed data is never staler than "the last time this day was opened,"
at the cost of a short load on every navigation. Revisit this if the CLI
round-trip cost ever makes that cost worth avoiding.

A fetch superseded by a newer navigation (the user moved to a different day
before it returned) is never killed — it's left to finish on its own, and
only its *result* is discarded. `gcal-agenda-cli` writes any Gemini meeting
notes it finds to disk as a side effect of every call, independent of
whether its JSON output ends up displayed; killing an in-flight fetch just
because the user moved on would abort that write for no benefit.
