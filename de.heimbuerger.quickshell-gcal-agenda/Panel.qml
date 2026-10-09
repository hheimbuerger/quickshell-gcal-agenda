import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Data owner and day-agenda popup for the calendar agenda widget. BarWidget.qml
// (the bar label) reads its display data off this loaded panel, the same
// split clock/weather use between their BarWidget.qml shell and Panel.qml.
Panel {
  id: root
  moduleName: "de.heimbuerger.quickshell-gcal-agenda"
  ipcTarget: "de.heimbuerger.quickshell-gcal-agenda"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  // Qt.resolvedUrl resolves relative to *this file's own* location — the
  // same mechanism BarWidget.qml already uses to find this file
  // (Qt.resolvedUrl("Panel.qml")). No install-time path editing required:
  // wherever this plugin is cloned/symlinked, gcal-agenda-cli/ and
  // open-meeting-chromium.sh are right there relative to it.
  function urlToPath(url) {
    return decodeURIComponent(String(url).replace(/^file:\/\//, ""))
  }

  // gcal-agenda-cli/ is a sibling of this plugin directory, not inside it
  // (it's a standalone uv project with its own venv/lockfile/OAuth token) —
  // see CLAUDE.md for the repo layout. Deliberately *not* resolved here via
  // Qt.resolvedUrl("../gcal-agenda-cli"): this plugin dir is itself reached
  // through a symlink (~/.config/omarchy/plugins/...), and a plain `cd ..`
  // after following a symlink lands back in the symlink's own parent
  // (~/.config/omarchy/plugins), not the real filesystem parent — confirmed
  // directly against this checkout. `realpath` in the shell command below
  // canonicalizes first, so it's correct regardless of whether Quickshell
  // itself hands QML the symlink path or an already-resolved real one.
  readonly property string pluginDir: urlToPath(Qt.resolvedUrl("."))
  readonly property string defaultLaunchScript: urlToPath(Qt.resolvedUrl("open-meeting-chromium.sh"))
  // Set via `omarchy bar set de.heimbuerger.quickshell-gcal-agenda meetingLaunchScript <path>`
  // to use your own script instead of the bundled Chromium one — see
  // README.md § Chromium meeting window.
  readonly property string launchScript: {
    var custom = root.setting("meetingLaunchScript", "")
    return custom && custom.length > 0 ? custom : root.defaultLaunchScript
  }
  // Set via `omarchy bar set de.heimbuerger.quickshell-gcal-agenda name <Name>` (see
  // README.md § Installation) — not a value to hand-edit here. Defaults to
  // an obvious placeholder rather than a real name, so an unconfigured
  // install is easy to notice (1-on-1 matching just never fires) instead
  // of silently matching against the wrong name.
  readonly property string myName: root.setting("name", "John Doe")

  // ---- Title normalization (moved here from the Python side, which no
  //      longer knows or cares about display formatting — see
  //      PLUGIN-SPEC.md § Title normalization). Rewrites "<other> / Alice"
  //      or "Alice / <other>" to "1-on-1 w/
  //      <other>", where "Alice" is myName. Mirrors the previous Python
  //      regex exactly (non-greedy .+? on both branches).
  function escapeRegExp(s) {
    return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
  }

  readonly property var oneOnOnePattern: {
    if (!root.myName) return null
    var escaped = root.escapeRegExp(root.myName)
    return new RegExp("^(.+?) / " + escaped + "$|^" + escaped + " / (.+?)$")
  }

  function displayTitle(rawTitle) {
    if (!root.oneOnOnePattern) return rawTitle
    var m = root.oneOnOnePattern.exec(rawTitle)
    if (!m) return rawTitle
    return "1-on-1 w/ " + (m[1] || m[2])
  }
  // Set via `omarchy bar set de.heimbuerger.quickshell-gcal-agenda dayStartHour <0-23>`.
  // Your "day" runs from this hour to this hour the next calendar day —
  // e.g. at 1am with dayStartHour=6, an 8am event today isn't shown yet
  // (it belongs to the day starting at 6am, which hasn't arrived), "today"
  // in the day-nav header is still yesterday's date, and stepping the
  // arrows steps whole dayStartHour-to-dayStartHour windows, not midnights
  // (see todayIso below and CLI-SPEC.md § Day window). Defaults to 0
  // (plain midnight-to-midnight, i.e. no effect) since that shift is
  // unintuitive — it exists for people who mentally treat the hours right
  // after midnight as still "yesterday" (AG-31).
  readonly property int dayStartHour: root.setting("dayStartHour", 0)
  // Window (in minutes before start) over which an upcoming event's color
  // ramps from plain foreground to urgent red — see upcomingColor().
  readonly property int gradientWindowMinutes: 30
  readonly property int refreshIntervalSeconds: 60
  // How a chromium-meeting window's presence is polled (see meetingWindowOpen).
  readonly property int meetingWindowPollSeconds: 10
  // The one shared left/right inset rule for BOTH popups' actual content
  // (an agenda row's own text, the meeting-notes body) — deliberately
  // separate from whatever card padding the popup itself already applies,
  // and deliberately the single place this number lives, so the two
  // popups can't drift out of alignment with each other again the way
  // they did when the sidebar had its own separately-tuned inset.
  readonly property int contentInset: Style.space(10)

  // ---- Data. `eventsData` only ever gets replaced by a successful fetch —
  //      a script-reported error (AG-D5) sets `fetchError` but leaves the
  //      last good payload in place, so a flaky poll never blanks the widget.
  property var eventsData: null
  property string fetchError: ""
  property int retries: 0
  // Advances on a short timer, independent of the data poll, so "23m
  // remaining" ticks down between 60s polls instead of holding still.
  property date lastTick: new Date()

  readonly property bool loaded: root.eventsData !== null
  readonly property bool hasError: root.fetchError !== ""

  // ---- Development aid, off unless explicitly switched on with
  //      `omarchy bar set de.heimbuerger.quickshell-gcal-agenda devFakeNoteEvents true --json`
  //      (see the repo root's CLAUDE.md). Lets the hover sidebar be
  //      worked on without real notes-bearing appointments on the calendar:
  //      synthetic rows spanning "now" (offset a few minutes apart so they
  //      don't overlap), each pointing at a fixture in dev-fixtures/,
  //      exercising the exact same hover -> notes_html_path -> cat -> render
  //      pipeline a real event would. Three variants, to cover the cases the
  //      sidebar renders differently: long content that has to scroll, a
  //      genuinely short one-liner, and notes_html_path pointing at a file
  //      that deliberately doesn't exist (forcing extractSummarySection's
  //      "(no summary found)" fallback) — the same case a real event hits if
  //      Gemini notes hadn't finished generating yet when polled.
  readonly property bool debugInjectFakeEvent: root.setting("devFakeNoteEvents", false) === true
  readonly property var debugFakeEvents: {
    var now = new Date()
    function fake(id, title, offsetMin, notesHtmlPath) {
      var start = new Date(now.getTime() + offsetMin * 60000)
      var end = new Date(start.getTime() + 20 * 60000)
      return {
        id: id, title: title,
        start: start.toISOString(), end: end.toISOString(),
        all_day: false, location: "",
        conference_uri: "https://meet.google.com/xxx-xxxx-xxx", html_link: "",
        notes_path: notesHtmlPath.replace(/\.html$/, ".md"),
        notes_html_path: notesHtmlPath,
        notes_summary_link: "https://docs.google.com/document/d/fake-doc-id/edit",
      }
    }
    // Checked in next to this file rather than written to a temp directory,
    // so the fixtures survive reboots and tmp cleanups and this switch works
    // the moment it's turned on. notes-missing.html is deliberately absent —
    // that's the case it tests.
    var base = root.urlToPath(Qt.resolvedUrl("dev-fixtures/"))
    return [
      fake("debug-fake-event-long", "Prototype Sidebar Demo (Long)", -15, base + "notes-long.html"),
      fake("debug-fake-event-short", "Prototype Sidebar Demo (Short)", 30, base + "notes-short.html"),
      fake("debug-fake-event-missing", "Prototype Sidebar Demo (No Summary)", 75, base + "notes-missing.html"),
    ]
  }

  readonly property var allEvents: {
    var events = root.loaded && root.eventsData.events ? root.eventsData.events : []
    return root.debugInjectFakeEvent ? events.concat(root.debugFakeEvents) : events
  }

  function findEvent(id) {
    if (!id) return null
    for (var i = 0; i < allEvents.length; i++) if (allEvents[i].id === id) return allEvents[i]
    return null
  }

  readonly property var currentEvent: root.loaded ? findEvent(root.eventsData.current) : null
  readonly property var nextEvent: root.loaded ? findEvent(root.eventsData.next) : null
  readonly property bool hasJoinTarget: !!root.currentEvent || !!root.nextEvent

  // ---- Day navigation (see CONTEXT.md and docs/adr/0001-0002 for the
  //      terminology and the reasoning behind the two decisions below).
  //
  //      browsedDateIso === "" is the sentinel for "today-tracking": the
  //      popup always follows the real current day rather than a date
  //      captured once, so it can be closed while on today and reopened on
  //      a later real day without ever going stale. It only becomes a
  //      concrete "YYYY-MM-DD" once the user has explicitly navigated away;
  //      jumpToToday() resets it back to the sentinel, not to today's
  //      literal date, specifically so it keeps auto-tracking afterwards.
  property string browsedDateIso: ""
  property var browsedEventsData: null
  property string browsedFetchError: ""
  property int browsedRetries: 0

  // Set via `omarchy bar set de.heimbuerger.quickshell-gcal-agenda skipWeekends false --json`
  // to turn this off — `--json` matters, since without it the value is stored
  // as the string "false" and this `=== true` check reads it wrong.
  // Defaults on: arrow navigation stepping straight into a
  // weekend is the less useful default for a work calendar.
  readonly property bool skipWeekends: root.setting("skipWeekends", true) === true

  function isoDate(d) {
    return Qt.formatDate(d, "yyyy-MM-dd")
  }

  // Derived from lastTick (already ticking every 15s for the countdown
  // display) rather than a fresh `new Date()`, so "today" rolling over
  // while the popup happens to be open is picked up the same way anything
  // else driven by lastTick is. Shifted by dayStartHour (AG-31), mirroring
  // gcal-agenda-cli's own day_bounds(): before dayStartHour, "today" is
  // still yesterday's date. This keeps the day-nav label, arrow-stepping,
  // and the actual fetch window (both driven off this same value, directly
  // or via effectiveDateIso) all agreeing on which day is "today" — with
  // the default dayStartHour of 0 this is just plain midnight-to-midnight.
  readonly property string todayIso: {
    var d = new Date(root.lastTick)
    if (d.getHours() < root.dayStartHour) d.setDate(d.getDate() - 1)
    return root.isoDate(d)
  }
  // Whenever this equals todayIso — whether because browsedDateIso is the
  // sentinel, or because stepping happened to land back on a concrete date
  // that's today — the agenda list reuses eventsData (the same
  // continuously-polled payload driving the bar label) instead of running
  // a dedicated fetch, since there's nothing a separate fetch would get
  // that the live poll doesn't already have.
  readonly property string effectiveDateIso: root.browsedDateIso || root.todayIso
  readonly property bool viewingToday: root.effectiveDateIso === root.todayIso

  function stepDate(iso, deltaDays) {
    var d = new Date(iso + "T00:00:00")
    d.setDate(d.getDate() + deltaDays)
    return root.isoDate(d)
  }

  function isWeekend(iso) {
    var day = new Date(iso + "T00:00:00").getDay()
    return day === 0 || day === 6
  }

  // Only the destination is checked — stepping away from a weekend day
  // (were viewDate ever parked on one) is never blocked, only landing on one.
  function stepBusinessDay(iso, direction) {
    var next = root.stepDate(iso, direction)
    while (root.isWeekend(next)) next = root.stepDate(next, direction)
    return next
  }

  // "Today" / "Yesterday (<Weekday>)" / "Tomorrow (<Weekday>)" — the
  // weekday suffix on Yesterday/Tomorrow exists because, with a non-zero
  // dayStartHour, the browsed date can silently differ from the real
  // calendar weekday (AG-31), so those two labels tie the relative name
  // back to an unambiguous day; Today never needs it since it always names
  // the day you're actually in. -> a bare weekday name for the rest of the
  // Monday-Sunday week containing today (either direction) -> "Last/Next
  // <Weekday>" for the adjacent week -> a plain day-month date (plus year,
  // only when it differs from today's) beyond that.
  function formatDayLabel(iso) {
    if (iso === root.todayIso) return "Today"

    var d = new Date(iso + "T00:00:00")
    var weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    var today = new Date(root.todayIso + "T00:00:00")
    var diffDays = Math.round((d - today) / 86400000)
    if (diffDays === -1) return "Yesterday (" + weekdayNames[d.getDay()] + ")"
    if (diffDays === 1) return "Tomorrow (" + weekdayNames[d.getDay()] + ")"

    var mondayOffset = (today.getDay() + 6) % 7
    var weekStart = new Date(today)
    weekStart.setDate(weekStart.getDate() - mondayOffset)
    var weekEnd = new Date(weekStart)
    weekEnd.setDate(weekEnd.getDate() + 6)

    if (d >= weekStart && d <= weekEnd) return weekdayNames[d.getDay()]

    var lastWeekStart = new Date(weekStart)
    lastWeekStart.setDate(lastWeekStart.getDate() - 7)
    if (d >= lastWeekStart && d < weekStart) return "Last " + weekdayNames[d.getDay()]

    var nextWeekEnd = new Date(weekEnd)
    nextWeekEnd.setDate(nextWeekEnd.getDate() + 7)
    if (d > weekEnd && d <= nextWeekEnd) return "Next " + weekdayNames[d.getDay()]

    var fmt = d.getFullYear() === today.getFullYear() ? "ddd d MMM" : "ddd d MMM yyyy"
    return Qt.formatDate(d, fmt)
  }

  // The popup's agenda list, as opposed to `allEvents` (which stays
  // eventsData-only, unaffected by browsing, since currentEvent/nextEvent
  // and the bar label must keep reflecting real-now regardless of what day
  // is browsed).
  //
  // Declined events (gcal-agenda-cli's `declined`) only show up here once
  // they've ended (AG-33): before that there's nothing in them for you, but
  // afterwards their Gemini notes may well be worth reading. The bar label
  // never sees them at all — gcal-agenda-cli already excludes them from
  // current/next.
  readonly property var displayedEvents: {
    var events = root.viewingToday ? root.allEvents
      : (root.browsedEventsData && root.browsedEventsData.events) ? root.browsedEventsData.events : []
    return events.filter(function(event) { return !event.declined || root.hasEnded(event) })
  }
  readonly property bool displayedLoaded: root.viewingToday ? root.loaded : root.browsedEventsData !== null
  readonly property string displayedFetchError: root.viewingToday ? root.fetchError : root.browsedFetchError

  function navigateDay(direction) {
    var next = root.skipWeekends
      ? root.stepBusinessDay(root.effectiveDateIso, direction)
      : root.stepDate(root.effectiveDateIso, direction)
    root.browsedDateIso = next
    root.refreshBrowsedDay()
  }

  function jumpToToday() {
    root.browsedDateIso = ""
  }

  // No-op once already on today — reused by open() (so reopening the popup
  // while parked on a browsed day always shows data no older than "the last
  // time this day was opened", per docs/adr/0002) and by navigateDay().
  function refreshBrowsedDay() {
    if (root.viewingToday) return
    root.browsedEventsData = null
    root.browsedFetchError = ""
    root.browsedRetries = 0
    root.startBrowseFetch(root.browsedDateIso)
  }

  function startBrowseFetch(iso) {
    if (browseProc.running) {
      // A previous browsed-day fetch is still in flight — let it run to
      // completion rather than killing it (it's still writing Gemini notes
      // to disk as a side effect even though its own result is about to be
      // superseded, and that write should finish regardless of whether the
      // user is still looking at this particular day). This one is picked
      // up from onExited once that fetch actually finishes on its own.
      browseProc.pendingIso = iso
    } else {
      root.launchBrowseFetch(iso)
    }
  }

  function launchBrowseFetch(iso) {
    browseProc.requestedIso = iso
    browseProc.command = ["bash", "-lc", "cd \"$(realpath " + Util.shellQuote(root.pluginDir) + ")/../gcal-agenda-cli\""
      + " && uv run cli.py events --json --day-start-hour " + root.dayStartHour + " --date " + iso]
    browseProc.running = true
  }

  function scheduleBrowsedRetry() {
    if (root.browsedRetries >= 3) return
    root.browsedRetries++
    browsedRetryTimer.restart()
  }

  readonly property color urgentColor: root.bar ? root.bar.urgent : Color.urgent

  function lerpColor(a, b, t) {
    var ct = Math.max(0, Math.min(1, t))
    return Qt.rgba(a.r + (b.r - a.r) * ct, a.g + (b.g - a.g) * ct, a.b + (b.b - a.b) * ct, a.a + (b.a - a.a) * ct)
  }

  // Color for an event that hasn't started yet: plain foreground outside
  // gradientWindowMinutes, ramping smoothly to urgent red as start nears —
  // a continuous gradient rather than a hard threshold flip, so the bar
  // doesn't jump straight to alarm-red the instant a cutoff is crossed.
  // The ramp is eased (t^4, not linear) so most of gradientWindowMinutes
  // stays a faint reddish tint and the visible ramp concentrates into
  // roughly the last 10 minutes before start.
  function upcomingColor(minutesUntilStart) {
    if (minutesUntilStart >= root.gradientWindowMinutes) return root.barForeground
    var t = 1 - (minutesUntilStart / root.gradientWindowMinutes)
    var eased = t * t * t * t
    return lerpColor(root.barForeground, root.urgentColor, eased)
  }

  // Color for an event that's currently in progress: urgent red until a
  // chromium-meeting window is actually open (you might be late — click to
  // join), then muted once it is (handled, no action needed). Reaching now
  // urgent this way is the gradient's natural endpoint at minutesUntil=0.
  readonly property color inMeetingColor: root.meetingWindowOpen ? Color.muted : root.urgentColor

  // Out-of-office events (Calendar's own eventType, see gcal-agenda-cli
  // CLI-SPEC.md AG-D8) need no join-urgency countdown, so they're colored
  // the same deliberately-unremarkable tone as "joined a meeting" rather
  // than getting a color of their own — and that color always wins over
  // the current/upcoming state machine below (AG-32), since an
  // out-of-office event is never something to act on.
  readonly property color outOfOfficeColor: Color.muted
  readonly property string outOfOfficeGlyph: "󰀝" // nf-md-airplane

  function isOutOfOffice(event) {
    return !!(event && event.out_of_office)
  }

  readonly property string stateName: !root.loaded ? "loading"
    : root.hasError ? "error"
    : root.currentEvent ? "in-meeting"
    : root.nextEvent ? "has-next" : "free"

  function colorForKind(kind) {
    switch (kind) {
      case "error": return root.urgentColor
      case "in-meeting": return root.inMeetingColor
      case "has-next": return root.barForeground
      // "free"/"loading": deliberately the same plain foreground clock and
      // weather use for their normal text, not a dimmed/muted tone — the
      // idle state should draw the least attention, not look broken.
      default: return root.barForeground
    }
  }

  readonly property color stateColor: !root.loaded ? root.barForeground
    : root.hasError ? root.urgentColor
    : root.currentEvent ? (root.isOutOfOffice(root.currentEvent) ? root.outOfOfficeColor : root.inMeetingColor)
    : root.nextEvent ? (root.isOutOfOffice(root.nextEvent) ? root.outOfOfficeColor : root.upcomingColor(Math.max(0, Math.round((new Date(root.nextEvent.start) - root.lastTick) / 60000))))
    : root.barForeground

  // Mirrors stateColor's current-then-next precedence. Drives the single
  // leading calendar glyph (both the vertical bar's lone glyph, AG-7, and
  // the horizontal label's fixed leading icon) swapping to outOfOfficeGlyph
  // — there's one glyph for the whole widget, not one per segment, so it
  // follows whichever event is actually governing the state color.
  readonly property bool stateIsOutOfOffice: root.loaded && !root.hasError
    && (root.currentEvent ? root.isOutOfOffice(root.currentEvent)
        : root.nextEvent ? root.isOutOfOffice(root.nextEvent) : false)

  function formatUntil(mins) {
    // Always HH:MMh, never just "37h" — the whole point of this format is
    // that it's unambiguous, which a bare minute count isn't.
    var h = Math.floor(mins / 60), m = mins % 60
    return String(h).padStart(2, "0") + ":" + String(m).padStart(2, "0") + "h"
  }

  // Bar-label content: one segment per current/next event, plus a trailing
  // error marker if the last poll failed — the stale data above stays on
  // screen instead of being replaced by an error message (AG-17).
  readonly property var displaySegments: {
    if (!root.loaded) return [{ title: "Loading agenda…", bracket: "", color: colorForKind("loading") }]
    var segs = []
    if (root.currentEvent) {
      var remaining = Math.max(0, Math.round((new Date(root.currentEvent.end) - root.lastTick) / 60000))
      var currentColor = root.isOutOfOffice(root.currentEvent) ? root.outOfOfficeColor : root.inMeetingColor
      segs.push({ title: root.displayTitle(root.currentEvent.title), bracket: remaining + "m remaining", color: currentColor })
    }
    if (root.nextEvent) {
      var until = Math.max(0, Math.round((new Date(root.nextEvent.start) - root.lastTick) / 60000))
      var nextColor = root.isOutOfOffice(root.nextEvent) ? root.outOfOfficeColor : root.upcomingColor(until)
      segs.push({
        title: root.displayTitle(root.nextEvent.title),
        bracket: "in " + formatUntil(until),
        color: nextColor
      })
    }
    if (segs.length === 0) segs.push({ title: "No more meetings", bracket: "", color: colorForKind("free") })
    if (root.hasError) segs.push({ title: "⚠", bracket: "", color: colorForKind("error") })
    return segs
  }

  // ---- Popup proximity coloring (AG-9). Mirrors the bar label's gradient/
  //      in-meeting logic so a row looks the same whether you're reading it
  //      off the bar or the popup.
  function hasEnded(event) {
    return new Date(event.end) <= root.lastTick
  }

  function proximityKind(event) {
    if (event.all_day) return "allday"
    var start = new Date(event.start)
    var end = new Date(event.end)
    if (root.lastTick >= start && root.lastTick < end) return "current"
    if (end <= root.lastTick) return "past"
    return "upcoming"
  }

  function proximityColor(event, kind) {
    switch (kind) {
      case "current": return root.inMeetingColor
      case "past": return Qt.darker(root.barForeground, 2.0)
      case "allday": return Qt.darker(root.barForeground, 1.4)
      case "upcoming": return root.upcomingColor((new Date(event.start) - root.lastTick) / 60000)
      default: return root.barForeground
    }
  }

  function formatRange(event) {
    if (event.all_day) return "All day"
    return Qt.formatTime(new Date(event.start), "HH:mm") + "–" + Qt.formatTime(new Date(event.end), "HH:mm")
  }

  // ---- Actions. bar.run() execs through `bash -lc` (a login shell).
  //      launchMeeting() is the only place that invokes the (possibly
  //      user-supplied) launch script — QML never contains a literal
  //      meeting-provider URL itself, it only ever forwards one it already
  //      has cached from the last poll.
  function launchMeeting(url) {
    if (!root.bar || !url) return
    root.bar.run(Util.shellQuote(root.launchScript) + " " + Util.shellQuote(url))
  }

  function joinCurrentOrNext() {
    if (!root.bar || !root.loaded) return
    // Both the event's conference_uri and the overview-URL fallback are
    // already sitting in memory from this widget's own poll — no need to
    // shell out to re-derive either.
    var event = root.currentEvent || root.nextEvent
    var url = (event && event.conference_uri) || root.eventsData.meeting_overview_url
    launchMeeting(url)
  }

  function joinEvent(event) {
    if (!event || !event.conference_uri) return
    launchMeeting(event.conference_uri)
    root.close()
  }

  function startNewMeeting() {
    if (!root.bar || !root.loaded) return
    launchMeeting(root.eventsData.meeting_new_url)
    root.close()
  }

  function openMeetOverview() {
    if (!root.bar || !root.loaded) return
    launchMeeting(root.eventsData.meeting_overview_url)
    root.close()
  }

  // ---- Lifecycle. Overrides the base Panel's trivial open/close so a click,
  //      a hotkey summon, and an IPC "open" all refresh data and suppress the
  //      center-section hover reveal the same way clock/weather do.
  function open() {
    refresh()
    root.refreshBrowsedDay()
    root.controller.show()
    Qt.callLater(function() {
      if (root.opened) setCenterHoverRevealSuppressed(true)
    })
  }

  function close() {
    setCenterHoverRevealSuppressed(false)
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) close()
    else open()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  function setCenterHoverRevealSuppressed(value) {
    if (root.bar && typeof root.bar.setCenterHoverRevealSuppressed === "function")
      root.bar.setCenterHoverRevealSuppressed(value)
    else if (root.bar && "centerHoverRevealSuppressed" in root.bar)
      root.bar.centerHoverRevealSuppressed = value
  }

  function scheduleRetry() {
    if (root.retries >= 3) return
    root.retries++
    retryTimer.restart()
  }

  // ---- Diagnostics. The bar draws the same ⚠ for every failure below, and
  //      each monitor runs its own instance of this panel, so a past "⚠ on
  //      one screen only" is unexplainable after the fact unless the failure
  //      reaches the journal along with which screen it was. Every line
  //      carries the screen name and the `gcal-agenda:` prefix:
  //
  //          journalctl --user -b | grep gcal-agenda
  //
  //      Successful polls stay silent — three bars polling every 60s would
  //      otherwise write several thousand lines a day for no benefit.
  function screenName() {
    var window = (root.anchorItem && root.anchorItem.QsWindow) ? root.anchorItem.QsWindow.window : null
    return (window && window.screen && window.screen.name) ? window.screen.name : "?"
  }

  function logFailure(message) {
    console.warn("gcal-agenda: [" + root.screenName() + "] " + message)
  }

  function refresh() {
    root.retries = 0
    // A poll landing while the previous one is still in flight is normal for
    // a slow API call, but a fetch that never finishes would wedge this
    // instance permanently — refresh() is the only thing that ever restarts
    // it, and `fetchError` only clears on a successful one. Logging the skip
    // (with how long it's been stuck) is what separates "one bad poll" from
    // "this bar stopped polling hours ago" in hindsight.
    if (agendaProc.running) {
      root.logFailure("poll skipped, previous fetch still running after "
        + Math.round((Date.now() - agendaProc.startedAt) / 1000) + "s")
      return
    }
    agendaProc.running = true
  }

  Component.onCompleted: refresh()

  Process {
    id: agendaProc
    // gcal-agenda-cli is a uv project of its own (OAuth token, venv,
    // lockfile all live relative to it), so this cd's into it rather than
    // invoking cli.py by absolute path the way the old single-file script
    // could be.
    command: ["bash", "-lc", "cd \"$(realpath " + Util.shellQuote(root.pluginDir) + ")/../gcal-agenda-cli\""
      + " && uv run cli.py events --json --day-start-hour " + root.dayStartHour]

    // Wall-clock start of the fetch currently in flight, for the "still
    // running after Ns" line in refresh().
    property double startedAt: 0
    onRunningChanged: if (running) agendaProc.startedAt = Date.now()

    // cli.py reports its own failures as JSON on stdout and exits 0 (AG-D5),
    // so a non-zero exit or anything on stderr means the wrapper itself
    // broke — uv, the venv, the login shell — before cli.py could report.
    // Neither surfaces in the widget at all, which is exactly why they need
    // to be in the journal.
    onExited: function(exitCode, exitStatus) {
      if (exitCode !== 0) root.logFailure("fetch exited with code " + exitCode + " (status " + exitStatus + ")")
    }

    stderr: StdioCollector {
      onStreamFinished: {
        var err = String(text || "").trim()
        if (err !== "") root.logFailure("fetch stderr: " + err)
      }
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) {
          root.logFailure("fetch returned no output (retry " + (root.retries + 1) + " of 3)")
          root.scheduleRetry()
          return
        }
        try {
          var parsed = JSON.parse(raw)
          root.retries = 0
          if (parsed.error) {
            // Script-reported failure (e.g. Calendar API unreachable):
            // record the error but keep whatever eventsData we already had.
            root.logFailure("fetch failed: " + parsed.error)
            root.fetchError = String(parsed.error)
          } else {
            // Logged so an incident has an end as well as a start — without
            // it the journal shows when the ⚠ appeared but never when it
            // cleared.
            if (root.fetchError !== "") root.logFailure("fetch recovered, clearing error")
            root.eventsData = parsed
            root.fetchError = ""
          }
        } catch (e) {
          root.logFailure("fetch returned unparseable output (" + raw.length + " bytes), first 200: "
            + raw.substring(0, 200))
          root.scheduleRetry()
        }
      }
    }
  }

  Timer {
    id: retryTimer
    interval: 5000
    onTriggered: if (!agendaProc.running) agendaProc.running = true
  }

  // ---- Browsed-day fetch: only runs when effectiveDateIso isn't today (see
  //      viewingToday) — a dedicated one-shot `--date <iso>` call, never
  //      cached (docs/adr/0002) and never on the 60s poll agendaProc uses.
  Process {
    id: browseProc
    property string requestedIso: ""
    // Set by startBrowseFetch() when a newer navigation supersedes a fetch
    // still in flight — that fetch is left running to completion (not
    // killed, see startBrowseFetch), so this is only picked up once it
    // exits on its own.
    property string pendingIso: ""

    onExited: {
      if (browseProc.pendingIso !== "") {
        var iso = browseProc.pendingIso
        browseProc.pendingIso = ""
        root.launchBrowseFetch(iso)
      }
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // Stale result — a newer navigation (or a jump back to today)
        // superseded this request before it returned. Discard rather than
        // overwrite what's now on screen.
        if (browseProc.requestedIso !== root.browsedDateIso) return
        var raw = String(text || "").trim()
        if (!raw) {
          root.logFailure("browsed-day fetch for " + browseProc.requestedIso + " returned no output")
          root.scheduleBrowsedRetry()
          return
        }
        try {
          var parsed = JSON.parse(raw)
          root.browsedRetries = 0
          if (parsed.error) {
            root.logFailure("browsed-day fetch for " + browseProc.requestedIso + " failed: " + parsed.error)
            root.browsedFetchError = String(parsed.error)
          } else {
            root.browsedEventsData = parsed
            root.browsedFetchError = ""
          }
        } catch (e) {
          root.logFailure("browsed-day fetch for " + browseProc.requestedIso + " returned unparseable output ("
            + raw.length + " bytes), first 200: " + raw.substring(0, 200))
          root.scheduleBrowsedRetry()
        }
      }
    }
  }

  Timer {
    id: browsedRetryTimer
    interval: 5000
    onTriggered: if (!root.viewingToday) root.startBrowseFetch(root.browsedDateIso)
  }

  Timer {
    interval: root.refreshIntervalSeconds * 1000
    running: true
    repeat: true
    onTriggered: root.refresh()
  }

  Timer {
    interval: 15000
    running: true
    repeat: true
    onTriggered: root.lastTick = new Date()
  }

  // ---- "Are you actually in the meeting" signal for inMeetingColor:
  //      whether a chromium-meeting-classed window currently exists. This is
  //      a window-manager fact, not calendar data, so it's polled directly
  //      here rather than routed through gcal-agenda-cli — and it covers
  //      joining any way (bar click, popup row, or the pinned Meet-overview
  //      row), not just clicks this widget itself triggered.
  property bool meetingWindowOpen: false

  Process {
    id: meetingWindowProc
    command: ["bash", "-lc", "hyprctl clients -j | jq -e 'any(.[]; .class==\"chromium-meeting\")' >/dev/null 2>&1"]
    onExited: function(exitCode) { root.meetingWindowOpen = exitCode === 0 }
  }

  Timer {
    interval: root.meetingWindowPollSeconds * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!meetingWindowProc.running) meetingWindowProc.running = true
  }

  // ---- Hover sidebar: reads the Gemini "Summary" section straight off the
  //      HTML sidecar gcal-agenda-cli already wrote (event.notes_html_path,
  //      next to the .md note itself), rather than carrying summary text in
  //      the polled JSON — that stays lean since most events aren't hovered
  //      most of the time. HTML rather than the .md file itself because
  //      Qt's Text.MarkdownText renders with zero block-level margins
  //      (QTBUG-75662, confirmed via web research, not a Quickshell bug);
  //      the .html sidecar has the same content with inline margin styles,
  //      rendered here via Text.RichText instead.
  property var hoveredEvent: null
  property string hoveredSummaryHtml: ""
  readonly property bool hoveredNotesAvailable: !!(root.hoveredEvent && root.hoveredEvent.notes_html_path)

  function setHoveredEvent(event) {
    hoverCloseTimer.stop()
    if (root.hoveredEvent === event) return
    root.hoveredEvent = event
    root.hoveredSummaryHtml = ""
    hoverLoadTimer.restart()
  }

  // Debounced rather than immediate on exit, so moving the mouse from a row
  // into the sidebar itself (to scroll/read it) doesn't flicker-close it —
  // both the row's and the sidebar's MouseAreas call this on exit, and
  // either one entering again cancels it.
  function requestCloseHover() {
    hoverCloseTimer.restart()
  }

  function extractSummarySection(fileText) {
    var marker = "<h2>Summary</h2>"
    var start = fileText.indexOf(marker)
    if (start === -1) return "<i>(no summary found)</i>"
    var rest = fileText.substring(start + marker.length)
    var endMarker = rest.indexOf("<h2>Transcript</h2>")
    var summary = endMarker === -1 ? rest : rest.substring(0, endMarker)
    return summary.trim()
  }

  function loadSummaryFor(event) {
    if (!event || !event.notes_html_path || summaryProc.running) return
    summaryProc.targetPath = event.notes_html_path
    summaryProc.command = ["bash", "-lc", "cat " + Util.shellQuote(event.notes_html_path)]
    summaryProc.running = true
  }

  Timer {
    id: hoverCloseTimer
    // Confirmed the sidebar's own nested MouseArea.onEntered isn't
    // reliably canceling this (it kept closing on a roughly fixed
    // schedule regardless of pointer position inside the sidebar) —
    // rather than trust that further, this checks PopupCard's own
    // `containsMouse` (a HoverHandler on the card itself, the mechanism
    // the framework exposes for exactly this) before actually closing,
    // and keeps re-arming instead of closing while it's still true.
    interval: 300
    onTriggered: {
      if (sidebarPanel.containsMouse) {
        hoverCloseTimer.restart()
        return
      }
      root.hoveredEvent = null
      root.hoveredSummaryHtml = ""
    }
  }

  // Debounced so quickly sweeping the mouse across several rows doesn't
  // spawn a `cat` per row passed over — only the row you actually settle on.
  Timer {
    id: hoverLoadTimer
    interval: 200
    onTriggered: root.loadSummaryFor(root.hoveredEvent)
  }

  Process {
    id: summaryProc
    property string targetPath: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // Stale result (hover moved on before this finished) — drop it.
        if (!root.hoveredEvent || root.hoveredEvent.notes_html_path !== summaryProc.targetPath) return
        root.hoveredSummaryHtml = root.extractSummarySection(String(text || ""))
      }
    }
  }

  // Invisible marker, offset from the bar icon by exactly this panel's own
  // fixed width + a gap, so the sidebar KeyboardPanel below (anchored to
  // this marker instead of the bar icon) resolves to sitting immediately
  // right of this one — see PROTOTYPE note on `sidebarPanel` below for why
  // this exists instead of just widening this panel.
  Item {
    id: sidebarAnchorMarker
    parent: root.anchorItem
    // KeyboardPanel's anchor-relative "top" branch CENTERS the popup on
    // the anchor point (x = anchorX + anchorWidth/2 - contentWidth/2), it
    // doesn't left-align to it — this marker has zero width, so its own
    // "anchorWidth/2" term is zero and the sidebar centers exactly on
    // wherever this marker's x is. To make the sidebar's *left edge* land
    // at panel's right edge + gap, the marker has to sit half the
    // sidebar's own width further right than that: offset = (this panel's
    // own anchorItem's width)/2 [to clear the button itself, matching
    // `panel`'s own centering] + panel's width/2 + sidebar's width/2 (so
    // the sidebar's center, not edge, lands panel-width+gap away) + gap.
    // Got this wrong the first time (used a plain anchorItem.width + gap,
    // which centers the sidebar overlapping panel's own top edge instead
    // of beside it) — this is the corrected version, still unverified
    // beyond one screenshot.
    x: root.anchorItem ? (root.anchorItem.width / 2 + Style.space(400) + Style.space(8)) : 0
    y: 0
    width: 0
    height: root.anchorItem ? root.anchorItem.height : 0
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(Math.min(mainColumn.implicitHeight, Style.space(480)))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Flickable {
        id: agendaScroll
        anchors.fill: parent
        contentWidth: width
        contentHeight: mainColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: mainColumn
          width: agendaScroll.width
          spacing: Style.space(8)

          // ---- Day navigation, replacing the old static "TODAY'S AGENDA"
          //      header. Styled after the clock plugin's month-nav
          //      (PanelActionButtons anchored to this row's own fixed-width
          //      outer edges with a negative margin, so they hold still
          //      regardless of label length) but with plain triangle glyphs.
          //      Clicking the center label jumps back to today (see
          //      jumpToToday()) — a no-op if already there.
          Item {
            id: dayNav
            width: parent.width
            height: dayNavCenter.height

            PanelActionButton {
              anchors.left: parent.left
              anchors.leftMargin: -Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              iconText: "◀"
              tooltipText: "Previous day"
              foreground: root.barForeground
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.navigateDay(-1)
            }

            Rectangle {
              id: dayNavCenter
              anchors.horizontalCenter: parent.horizontalCenter
              width: Style.space(160)
              height: dayNavLabel.implicitHeight + Style.space(10)
              radius: Style.cornerRadius
              color: dayNavMouse.containsMouse
                ? Style.hoverFillFor(root.barForeground, Color.accent)
                : "transparent"

              Text {
                id: dayNavLabel
                anchors.centerIn: parent
                textFormat: Text.PlainText
                horizontalAlignment: Text.AlignHCenter
                text: root.formatDayLabel(root.effectiveDateIso)
                color: root.barForeground
                font.family: root.bar ? root.bar.fontFamily : Style.font.family
                font.pixelSize: Style.font.body
              }

              MouseArea {
                id: dayNavMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.jumpToToday()
              }
            }

            PanelActionButton {
              anchors.right: parent.right
              anchors.rightMargin: -Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              iconText: "▶"
              tooltipText: "Next day"
              foreground: root.barForeground
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.navigateDay(1)
            }
          }

          // Shown exactly while dayContent below is faded out for a browsed-
          // day fetch in flight — a plain fade to blank read as "nothing is
          // happening" rather than "this is loading". Given a fixed,
          // roomy-ish height of its own (rather than sizing to the single
          // line of text) and centered within it, so the popup doesn't
          // visibly collapse-then-reexpand on every navigation the way it
          // would if this state took near-zero height like dayContent's
          // empty Repeater does.
          Item {
            visible: !root.displayedLoaded && root.displayedFetchError === ""
            width: parent.width
            height: Style.space(120)

            Text {
              anchors.centerIn: parent
              text: "Loading…"
              textFormat: Text.PlainText
              color: Qt.darker(root.barForeground, 1.5)
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.bodySmall
              font.italic: true
            }
          }

          // ---- The browsed day's content: error/empty text and the agenda
          //      rows. Fades out the moment navigation clears displayedLoaded
          //      (see startBrowseFetch/refreshBrowsedDay) and back in once
          //      the new day's data lands, instead of ever showing one day's
          //      rows under another day's label.
          Column {
            id: dayContent
            width: parent.width
            spacing: Style.space(8)
            opacity: root.displayedLoaded || root.displayedFetchError !== "" ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 200 } }

            Text {
              visible: root.displayedFetchError !== ""
              width: parent.width
              text: (root.viewingToday ? "Last refresh failed: " : "Couldn't load this day: ") + root.displayedFetchError
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              color: root.bar ? root.bar.urgent : Color.urgent
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.bodySmall
            }

            Text {
              visible: root.displayedLoaded && root.displayedFetchError === "" && root.displayedEvents.length === 0
              text: root.viewingToday ? "No events today." : "No events on this day."
              textFormat: Text.PlainText
              color: Qt.darker(root.barForeground, 1.5)
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.bodySmall
              font.italic: true
            }

            Repeater {
              // Not `model: root.displayedEvents` — a JS-array model has no
              // per-item identity, so Qt Quick can't tell an unchanged row
              // from a changed one: ANY reassignment of the array (which
              // every calendar poll does, even when the events are byte-
              // identical to the last poll) destroys and recreates every
              // single delegate. Confirmed directly via logging: on a
              // stationary hover, "allEvents RE-EVALUATED" fired every
              // ~12s from routine polling alone, and each time reset the
              // hovered row's MouseArea to a freshly-created instance,
              // re-firing onEntered and restarting the sidebar's load from
              // scratch — the actual cause of it looking permanently stuck
              // small, not a sizing bug. Binding to the count instead, with
              // each delegate looking up its own row via index, means a
              // poll that doesn't change the event count touches none of
              // the existing delegates (docs: "the following read-only
              // attached properties are available... index").
              model: root.displayedEvents.length

              Rectangle {
                id: rowRect
                required property int index
                readonly property var modelData: root.displayedEvents[index]
                width: mainColumn.width
                height: rowContent.implicitHeight + Style.space(10)
                radius: Style.cornerRadius
                readonly property string kind: root.proximityKind(modelData)
                readonly property color kindColor: root.proximityColor(modelData, kind)
                readonly property bool joinable: !!modelData.conference_uri
                readonly property bool hasNotes: !!modelData.notes_path
                readonly property bool interactive: joinable || hasNotes
                color: rowMouse.containsMouse && interactive
                  ? Style.hoverFillFor(root.barForeground, Color.accent)
                  : "transparent"

                Row {
                  id: rowContent
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: root.contentInset
                  anchors.rightMargin: root.contentInset
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(10)

                  Text {
                    text: root.formatRange(rowRect.modelData)
                    textFormat: Text.PlainText
                    color: rowRect.kindColor
                    font.family: root.bar ? root.bar.fontFamily : Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    width: Style.space(84)
                  }
                  Text {
                    text: root.displayTitle(rowRect.modelData.title)
                    textFormat: Text.PlainText
                    color: rowRect.kind === "past" ? Qt.darker(root.barForeground, 1.8) : root.barForeground
                    font.family: root.bar ? root.bar.fontFamily : Style.font.family
                    font.pixelSize: Style.font.body
                    font.strikeout: !!rowRect.modelData.declined
                    elide: Text.ElideRight
                    width: rowContent.width - Style.space(84) - Style.space(10)
                      - (rowRect.joinable ? Style.space(20) : 0)
                  }
                  Text {
                    visible: rowRect.joinable
                    text: "↗"
                    color: rowRect.kindColor
                    font.family: root.bar ? root.bar.fontFamily : Style.font.family
                    font.pixelSize: Style.font.body
                  }
                }

                MouseArea {
                  id: rowMouse
                  anchors.fill: parent
                  hoverEnabled: rowRect.interactive
                  enabled: rowRect.interactive
                  cursorShape: rowRect.joinable ? Qt.PointingHandCursor : Qt.ArrowCursor
                  onClicked: if (rowRect.joinable) root.joinEvent(rowRect.modelData)
                  onEntered: if (rowRect.hasNotes) root.setHoveredEvent(rowRect.modelData)
                  onExited: root.requestCloseHover()
                }
              }
            }
          }

          PanelSeparator {
            foreground: root.barForeground
          }

          // ---- Pinned "start a new meeting" affordance (AG-10a): an ad-hoc
          //      meeting, not tied to any calendar event, and — unlike the
          //      agenda above it — entirely unaffected by day navigation.
          //      Pinned at the bottom, below the agenda, so it doesn't read
          //      as part of whichever day is currently browsed.
          Rectangle {
            id: newMeetingRow
            width: parent.width
            height: newMeetingContent.implicitHeight + Style.space(12)
            radius: Style.cornerRadius
            color: newMeetingMouse.containsMouse
              ? Style.hoverFillFor(root.barForeground, Color.accent)
              : "transparent"

            Row {
              id: newMeetingContent
              anchors.left: parent.left
              anchors.leftMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(8)

              Text {
                text: "+"
                color: root.barForeground
                font.family: root.bar ? root.bar.fontFamily : Style.font.family
                font.pixelSize: Style.font.title
                font.bold: true
              }
              Text {
                text: "Start a new meeting"
                color: root.barForeground
                font.family: root.bar ? root.bar.fontFamily : Style.font.family
                font.pixelSize: Style.font.body
              }
            }

            MouseArea {
              id: newMeetingMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.startNewMeeting()
            }
          }

          // ---- Pinned link to the Meet overview screen (recent meetings,
          //      join-by-code) — distinct from starting an instant meeting above.
          Rectangle {
            id: meetOverviewRow
            width: parent.width
            height: meetOverviewContent.implicitHeight + Style.space(12)
            radius: Style.cornerRadius
            color: meetOverviewMouse.containsMouse
              ? Style.hoverFillFor(root.barForeground, Color.accent)
              : "transparent"

            Row {
              id: meetOverviewContent
              anchors.left: parent.left
              anchors.leftMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(8)

              Text {
                text: "↗"
                color: root.barForeground
                font.family: root.bar ? root.bar.fontFamily : Style.font.family
                font.pixelSize: Style.font.title
              }
              Text {
                text: "Open Meet"
                color: root.barForeground
                font.family: root.bar ? root.bar.fontFamily : Style.font.family
                font.pixelSize: Style.font.body
              }
            }

            MouseArea {
              id: meetOverviewMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.openMeetOverview()
            }
          }
        }
      }

    }
  }

  // ---- PROTOTYPE: the hover sidebar as a genuinely separate popup, not a
  //      resize of `panel` above. Widening `panel` itself (what an earlier
  //      version of this did) fed back into KeyboardPanel's own
  //      anchor-relative positioning (cardOrigin depends on contentWidth),
  //      which moved the hovered row out from under a mouse that never
  //      moved — closing the hover, shrinking the panel back, moving the
  //      row back under the cursor, reopening the hover, forever.
  //
  //      This is a PopupCard, not a second KeyboardPanel — that was the
  //      first attempt, and even with positioning fixed (no more visual
  //      overlap) it still flickered, because KeyboardPanel is a
  //      PanelWindow that grabs wlr keyboard focus; two of them competing
  //      for focus is a plausible second, independent source of the same
  //      symptom. PopupCard (xdg-popup via Quickshell's PopupWindow) with
  //      triggerMode: "hover" explicitly skips its own HyprlandFocusGrab
  //      ("so the cursor can move freely" per its own source comment) —
  //      it never asks for focus at all, so there's nothing for it to
  //      compete with `panel` over. No `focusTarget`/PanelKeyCatcher
  //      wrapper needed here since PopupCard doesn't have that property.
  //
  //      Positioning (sidebarAnchorMarker, above) is derived, not measured
  //      against `panel`'s actual resolved position — neither KeyboardPanel
  //      nor PopupCard expose one. Confirmed correct once already for
  //      KeyboardPanel's anchor formula; PopupCard's own anchor math is
  //      "analogous" per its source but not verified identical, so this
  //      may need the marker offset re-tuned again.
  PopupCard {
    id: sidebarPanel
    anchorItem: sidebarAnchorMarker
    owner: root.barIdentity
    bar: root.bar
    open: root.opened && root.hoveredNotesAvailable
    triggerMode: "hover"
    contentWidth: sidebarPanel.fittedContentWidth(Style.space(400))
    // Always the full cap, regardless of actual content — never a value
    // derived from summaryText's own implicitHeight. This popup is a real
    // xdg_popup Wayland surface, and confirmed via extensive live testing
    // (isolated QML repros, property-level logging, and matching screen
    // captures taken at the exact moment the log showed the "correct"
    // resolved height): once such a surface is mapped, nothing — not a
    // reactive implicitHeight binding, not an explicit reposition() call
    // (which does send a real xdg_popup.reposition() request with an
    // updated size, confirmed by reading Quickshell's own source) — ever
    // gets it to actually repaint at a new size. Quickshell's own
    // contentHeight/width/height properties settle on the right value and
    // hold it, but the composited surface stays frozen at whatever it
    // first mapped at regardless. Sizing at a constant cap sidesteps the
    // problem entirely by never needing a resize after the first (only)
    // map: short content just leaves blank space below it in the
    // Flickable, which is the accepted tradeoff for not fighting this.
    contentHeight: sidebarPanel.fittedContentHeight(Style.space(480))

      // ---- Hover sidebar content: the Gemini "Summary" for whichever row
      //      is currently hovered (root.hoveredEvent), independently
      //      scrollable. Its own MouseArea keeps it open while the pointer
      //      is over it (see requestCloseHover's debounce), so moving from
      //      the row into this popup to read/scroll it doesn't close it
      //      mid-transit.
      Flickable {
        id: summaryScroll
        anchors.fill: parent
        contentWidth: width
        // Not summaryColumn.implicitHeight — confirmed via a standalone
        // QML repro (Column + a Text child whose textFormat is RichText or
        // MarkdownText) that Column's own implicitHeight, and its
        // positioning of later siblings, simply does not update when such
        // a Text's content changes after creation (only the Text's own
        // implicitHeight updates correctly — real Qt/Quick Positioner bug,
        // reproduced identically with Markdown, not specific to this HTML
        // switch). Summing the two children's own implicitHeight directly
        // bypasses Column's for this. summaryColumn.y is included defensively
        // (it's 0 today, no Column-level offset — see summaryColumn) in case
        // that ever changes again; the trailing Style.space(10) is a bottom
        // margin so content doesn't butt flush against the scroll end.
        contentHeight: summaryColumn.y
          + sectionHeader.implicitHeight + summaryColumn.spacing + summaryText.implicitHeight
          + Style.space(10)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          onEntered: hoverCloseTimer.stop()
          onExited: root.requestCloseHover()
        }

        Column {
          id: summaryColumn
          // No extra x/y/width inset beyond the popup's own card padding —
          // matching mainColumn (the main day-agenda popup) below, which
          // relies solely on that same built-in padding rather than adding
          // a Column-level offset on top of it.
          width: summaryScroll.width
          spacing: Style.space(8)

          Item {
            id: sectionHeaderRow
            width: parent.width
            implicitHeight: sectionHeader.implicitHeight

            PanelSectionHeader {
              id: sectionHeader
              text: "MEETING NOTES"
              foreground: root.barForeground
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
            }

            Text {
              id: fullNotesLink
              anchors.right: parent.right
              anchors.verticalCenter: sectionHeader.verticalCenter
              visible: !!(root.hoveredEvent && root.hoveredEvent.notes_summary_link)
              text: "Full notes ↗"
              textFormat: Text.PlainText
              color: root.barForeground
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.caption
              font.underline: fullNotesLinkMouse.containsMouse

              MouseArea {
                id: fullNotesLinkMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: if (root.hoveredEvent && root.hoveredEvent.notes_summary_link)
                  Qt.openUrlExternally(root.hoveredEvent.notes_summary_link)
              }
            }
          }

          // Text.MarkdownText rendered headings/paragraphs with zero block
          // spacing — a real, still-open Qt bug (QTBUG-75662): its Markdown
          // importer doesn't preserve which block came from which Markdown
          // element, so a stylesheet has nothing to attach margins to (and
          // TextEdit.textDocument.defaultStyleSheet doesn't even exist in
          // QML — confirmed via journalctl, that attempt is what broke the
          // widget's load entirely before this). Inline style="..."
          // attributes bypass the bug since QTextHtmlParser reads them
          // directly, so gcal-agenda-cli now writes an HTML sidecar
          // (notes_html_path) with inline margins alongside the .md note,
          // and this renders that instead, via Text.RichText.
          Text {
            id: summaryText
            // Same root.contentInset the agenda popup's own row content
            // uses (rowContent, above) — Column only manages children's y,
            // leaving x free, so this positions independently of it.
            x: root.contentInset
            width: parent.width - root.contentInset * 2
            textFormat: Text.RichText
            wrapMode: Text.WordWrap
            text: root.hoveredSummaryHtml.length > 0 ? root.hoveredSummaryHtml : "Loading…"
            color: root.barForeground
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
          }
        }
      }
  }
}
