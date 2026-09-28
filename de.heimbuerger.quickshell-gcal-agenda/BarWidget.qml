import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Bar label for the calendar agenda: current/next meeting with a countdown,
// and the host for the day-agenda popup (Panel.qml owns fetching + state).
//
// Left click joins the current/next meeting directly (unchanged muscle
// memory from the old Waybar module); right click opens the day popup,
// which also carries the "start a new meeting" action that used to live on
// right-click before the popup existed.
BarWidget {
  id: root
  moduleName: "de.heimbuerger.quickshell-gcal-agenda"

  readonly property var panel: panelLoader.item
  readonly property var displaySegments: panel ? panel.displaySegments : []
  readonly property color stateColor: panel ? panel.stateColor : (bar ? bar.barForeground : Color.foreground)

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  function refresh() {
    if (panelLoader.item && panelLoader.item.refresh) panelLoader.item.refresh()
  }

  function togglePanel() {
    if (panelLoader.item && panelLoader.item.toggle) panelLoader.item.toggle()
  }

  function joinCurrentOrNext() {
    if (panelLoader.item && panelLoader.item.joinCurrentOrNext) panelLoader.item.joinCurrentOrNext()
  }

  // ---- Shape contract for shell.summon/hide/toggle routing
  //      (Bar.findPanelWidget requires open/close/opened on this root).
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false

  function open() { if (panelLoader.item) panelLoader.item.open() }
  function close() { if (panelLoader.item) panelLoader.item.close() }

  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false
  function closeForPopoutSwitch() { if (panelLoader.item) panelLoader.item.closeForPopoutSwitch() }

  // Not button.implicitWidth: WidgetButton sizes itself off its own internal
  // label, which we never populate (labelVisible is false — contentRow below
  // is what actually paints). Left as button.implicitWidth this widget's bar
  // slot came out near-zero-width regardless of the real label, so the
  // painted text overflowed into neighboring widgets' slots.
  implicitWidth: root.vertical ? button.implicitWidth : contentRow.implicitWidth + button.scaledHorizontalMargin * 2
  implicitHeight: button.implicitHeight

  // The bar draws an "open panel" underline/dot beneath whichever widget's
  // popup is open. Without these, ModuleSlot falls back to 55% of the whole
  // slot width, centered — an underline that covers only the middle of the
  // label instead of the label itself (see clock's button.labelWidth for
  // the pattern this mirrors).
  readonly property real openPanelIndicatorWidth: contentRow.implicitWidth
  readonly property real openPanelIndicatorHeight: Math.max(Style.space(10), Math.round(Style.bar.iconSlot * 0.55))

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  IpcHandler {
    target: "de.heimbuerger.quickshell-gcal-agenda"

    function refresh(): void { root.broadcast("refresh") }
    function join(): void { root.joinCurrentOrNext() }
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    horizontalMargin: root.vertical ? 0 : 8.75
    verticalPadding: 8.75
    tooltipText: ""

    onPressed: function(b) {
      if (b === Qt.RightButton) {
        // The popup opening instantly IS the feedback — no flash needed.
        root.togglePanel()
        return
      }
      clickFlash.opacity = 0.35
      flashResetTimer.restart()
      if (b === Qt.MiddleButton) root.broadcast("refresh")
      // Left click only joins when there's actually something to join —
      // "No more meetings" isn't a button to meet.google.com.
      else if (root.panel && root.panel.hasJoinTarget) root.joinCurrentOrNext()
    }

    // Immediate click confirmation for the actions with no other visible
    // response — join (opens Chrome, with no Quickshell-side UI change at
    // all) and refresh. bar.run() is fire-and-forget, so this is the only
    // feedback those clicks get. Flash on, then ease back off.
    Rectangle {
      id: clickFlash
      anchors.fill: parent
      radius: Style.cornerRadius
      color: Color.accent
      opacity: 0
      Behavior on opacity { NumberAnimation { duration: 520; easing.type: Easing.OutCubic } }
    }

    Timer {
      id: flashResetTimer
      interval: 60
      onTriggered: clickFlash.opacity = 0
    }

    // Vertical bars are 28px wide — too narrow for a title-plus-countdown
    // label, so show a single state-colored glyph and leave the detail to
    // the popup, which opens the same way (right click) in either orientation.
    OpticalGlyph {
      visible: root.vertical
      anchors.centerIn: parent
      text: (root.panel && root.panel.stateIsOutOfOffice) ? root.panel.outOfOfficeGlyph : "󰃭"
      fontFamily: button.fontFamily
      fontSize: Style.bar.iconFont
      color: root.stateColor
    }

    Row {
      id: contentRow
      visible: !root.vertical
      anchors.centerIn: parent
      spacing: Style.space(8)

      // Always-on calendar glyph, matching the vertical-bar fallback icon —
      // gives the label a fixed visual anchor separate from whatever sits
      // to its left (weather's icon, etc.) instead of starting cold with
      // "No more meetings" butted right up against the neighboring widget.
      Text {
        text: (root.panel && root.panel.stateIsOutOfOffice) ? root.panel.outOfOfficeGlyph : "󰃭"
        color: root.stateColor
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        renderType: Text.NativeRendering
      }

      Repeater {
        model: root.displaySegments

        Row {
          required property var modelData
          required property int index
          spacing: Style.space(6)

          // Plain "/" rather than a symbol glyph like "★": nothing else in
          // the bar separates multi-part labels, so this doesn't need to be
          // decorative — and a symbol outside the monospace font's coverage
          // silently pulls in a fallback font with different metrics, which
          // is what threw the baseline off here.
          Text {
            visible: index > 0
            text: "/"
            color: Qt.darker(button.foreground, 1.6)
            font.family: button.fontFamily
            font.pixelSize: button.fontSize
            renderType: Text.NativeRendering
          }
          Text {
            text: modelData.title
            textFormat: Text.PlainText
            color: modelData.color
            font.family: button.fontFamily
            font.pixelSize: button.fontSize
            renderType: Text.NativeRendering
          }
          Text {
            visible: modelData.bracket !== ""
            text: modelData.bracket
            textFormat: Text.PlainText
            color: Qt.darker(modelData.color, 1.6)
            font.family: button.fontFamily
            font.pixelSize: button.fontSize
            renderType: Text.NativeRendering
          }
        }
      }
    }
  }
}
