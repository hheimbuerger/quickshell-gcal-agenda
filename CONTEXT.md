# quickshell-gcal-agenda

An Omarchy bar-widget plugin that surfaces a Google Calendar agenda: a compact
bar label plus a day-agenda popup. This glossary covers the popup's
day-navigation concepts.

## Language

**Browsed day**:
The calendar day currently displayed in the agenda popup, as distinct from
the real current calendar day. Either the sentinel (see **Today-tracking**)
or a concrete date the user has explicitly navigated to.
_Avoid_: selected day, current day (ambiguous with the real current day)

**Today-tracking**:
The browsed day's default state: not pinned to any specific date, but always
resolving to whatever the real current day is at render time. This is what
lets the popup be closed while browsing "today" and reopened on a later real
day without showing a stale date under a "Today" label. Represented
internally as a sentinel value, distinct from a concrete date that merely
happens to equal today.
_Avoid_: storing "today" as a captured date

**Business day**:
A calendar day that is not a Saturday or Sunday. Relevant only to
arrow-navigation stepping when the skip-weekends setting is on; holidays are
not considered.

**Current week**:
The Monday-through-Sunday span containing the real current day. Determines
whether the browsed day's label uses a bare weekday name ("Monday") versus a
relative-week phrase ("Last Monday" / "Next Monday").

**Effective date**:
The concrete calendar date the browsed day currently resolves to — the real
current day when today-tracking, otherwise the stored concrete date. Used to
decide both the day label and which data source to render: whenever the
effective date equals the real current day, the agenda list renders from the
same live, continuously-polled data that drives the bar label; otherwise it
renders from a dedicated one-off fetch for that date.

**Pinned quick-action rows**:
The popup's "open a new meeting" / "open meeting overview" rows. Entirely
static and event-agnostic — not derived from any calendar event, and
unaffected by which day is browsed.
_Avoid_: confusing these with a per-event "join this meeting" action — no
such row exists
