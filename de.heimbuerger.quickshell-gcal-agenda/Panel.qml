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
  //      longer knows or cares about display formatting — see CLAUDE.md).
  //      Rewrites "<other> / Alice" or "Alice / <other>" to "1-on-1 w/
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
  // e.g. at 1am with the default of 6, an 8am event today isn't shown yet
  // (it belongs to the day starting at 6am, which hasn't arrived).
  readonly property int dayStartHour: root.setting("dayStartHour", 6)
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

  // ---- TEMPORARY prototype aid — remove debugInjectFakeEvent, debugFakeEvents,
  //      and this override once the hover-sidebar layout is settled. Lets the
  //      sidebar be tested without real notes-bearing appointments on the
  //      calendar: synthetic rows spanning "now" (offset a few minutes apart
  //      so they don't overlap), each pointing at placeholder HTML on disk,
  //      exercising the exact same hover -> notes_html_path -> cat -> render
  //      pipeline a real event would. Three variants specifically to check
  //      the short/no-summary case reported as cut off: long content, a
  //      genuinely short one-liner, and notes_html_path pointing at a file
  //      that doesn't exist (forcing extractSummarySection's "(no summary
  //      found)" fallback) — same case a real event would hit if Gemini
  //      notes hadn't finished generating yet when polled.
  readonly property bool debugInjectFakeEvent: true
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
    var base = "/tmp/gcal-agenda-debug/"
    return [
      fake("debug-fake-event-long", "Prototype Sidebar Demo (Long)", -15, base + "debug-fake-notes.html"),
      fake("debug-fake-event-short", "Prototype Sidebar Demo (Short)", 30, base + "debug-fake-notes-short.html"),
      fake("debug-fake-event-missing", "Prototype Sidebar Demo (No Summary)", 75, base + "debug-fake-notes-missing.html"),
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
    : root.currentEvent ? root.inMeetingColor
    : root.nextEvent ? root.upcomingColor(Math.max(0, Math.round((new Date(root.nextEvent.start) - root.lastTick) / 60000)))
    : root.barForeground

  function formatUntil(mins) {
    // Always HH:MMh, never just "37h" — the whole point of this format
    // (per CLAUDE.md) is that it's unambiguous, which a bare minute count
    // isn't.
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
      segs.push({ title: root.displayTitle(root.currentEvent.title), bracket: remaining + "m remaining", color: root.inMeetingColor })
    }
    if (root.nextEvent) {
      var until = Math.max(0, Math.round((new Date(root.nextEvent.start) - root.lastTick) / 60000))
      segs.push({
        title: root.displayTitle(root.nextEvent.title),
        bracket: "in " + formatUntil(until),
        color: root.upcomingColor(until)
      })
    }
    if (segs.length === 0) segs.push({ title: "No more meetings", bracket: "", color: colorForKind("free") })
    if (root.hasError) segs.push({ title: "⚠", bracket: "", color: colorForKind("error") })
    return segs
  }

  // ---- Popup proximity coloring (AG-9). Mirrors the bar label's gradient/
  //      in-meeting logic so a row looks the same whether you're reading it
  //      off the bar or the popup.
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

  function refresh() {
    root.retries = 0
    if (!agendaProc.running) agendaProc.running = true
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
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) { root.scheduleRetry(); return }
        try {
          var parsed = JSON.parse(raw)
          root.retries = 0
          if (parsed.error) {
            // Script-reported failure (e.g. Calendar API unreachable):
            // record the error but keep whatever eventsData we already had.
            root.fetchError = String(parsed.error)
          } else {
            root.eventsData = parsed
            root.fetchError = ""
          }
        } catch (e) {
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

          PanelSectionHeader {
            text: "TODAY'S AGENDA"
            foreground: root.barForeground
            fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
          }

          Text {
            visible: root.hasError
            width: parent.width
            text: "Last refresh failed: " + root.fetchError
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: root.bar ? root.bar.urgent : Color.urgent
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            visible: root.loaded && root.allEvents.length === 0
            text: "No events today."
            textFormat: Text.PlainText
            color: Qt.darker(root.barForeground, 1.5)
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.italic: true
          }

          Repeater {
            // Not `model: root.allEvents` — a JS-array model has no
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
            model: root.allEvents.length

            Rectangle {
              id: rowRect
              required property int index
              readonly property var modelData: root.allEvents[index]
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

          PanelSeparator {
            foreground: root.barForeground
          }

          // ---- Pinned "start a new meeting" affordance (AG-10a): an ad-hoc
          //      meeting, not tied to any calendar event. Pinned at the
          //      bottom, below the agenda — putting actions above a section
          //      titled "TODAY'S AGENDA" read as if they were part of it.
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
          // matching mainColumn (the main "TODAY'S AGENDA" popup) below,
          // which relies solely on that same built-in padding rather than
          // adding a Column-level offset on top of it.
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
