import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "Model.js" as Model

// Identify the music that is playing, from the Omarchy 4 bar. Every control is a
// qs.Ui component, so color, typography, spacing, rounding and border weights come
// from the active Omarchy theme rather than from anything hardcoded here.
Panel {
  id: root
  moduleName: "nille.listen"
  ipcTarget: "nille.listen"
  manageIpc: false

  // manageIpc: false so this panel owns the single IpcHandler its target allows,
  // and can expose identification to keybindings — which is the primary way this
  // widget gets used. Hearing something and reaching for the mouse is slower than
  // the song's remaining chorus.

  // LISTEN_DIR points the helper at a working tree instead of the installed
  // plugin, which is what makes tests/harness/run drive the code you are editing
  // rather than the last copy you installed.
  readonly property string pluginDir: Quickshell.env("LISTEN_DIR")
    || (Quickshell.env("HOME") + "/.config/omarchy/plugins/nille.listen")
  readonly property string helper: pluginDir + "/scripts/listen"

  // ---------------------------------------------------------------- theme

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color accent: Color.accent
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color faint: Qt.darker(foreground, 1.9)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Color.accent) : "transparent"
  readonly property color selectedFill: bar ? Style.selectedFillFor(bar.foreground, Color.accent) : "transparent"

  // No openPanelIndicatorWidth/Height hint: the bar's icon-sized default is
  // already right for a single-glyph widget, and nothing here reads the bar's
  // axis — one glyph looks the same on both.

  // ---------------------------------------------------------------- state

  // The last reply from `identify`, parsed. Null means nothing has been asked yet,
  // which is a different thing from an answer of "no match" and is drawn
  // differently — see Model.resultKind.
  property var result: null
  property var history: []
  property string lastError: ""

  property bool listening: false
  property int elapsedMs: 0
  readonly property string phase: Model.listenPhase(elapsedMs, clipSeconds)
  readonly property real progress: Model.progressFraction(elapsedMs, clipSeconds)
  readonly property bool hasMatch: Model.resultKind(result) === "match"

  readonly property int clipSeconds: Model.clampSeconds(setting("clipSeconds", Model.DEFAULT_SECONDS))
  readonly property bool micSource: String(setting(Model.SOURCE_KEY, "desktop")) === "mic"

  // Optimistic overrides for the two persisted controls, covering the round trip
  // out to `omarchy-shell` and back as a settings property change. Fast, but not
  // instant, and a chip that stays put for a beat after being clicked reads as
  // broken. Null means "no override"; cleared as soon as the real setting agrees.
  property var pendingSeconds: null
  property var pendingSource: null

  readonly property int shownSeconds: pendingSeconds !== null ? pendingSeconds : clipSeconds
  readonly property bool shownMic: pendingSource !== null ? pendingSource : micSource

  // Guarded on the raw settings rather than on the shown values, which the
  // overrides themselves feed — comparing against those would always agree and
  // never clear.
  onClipSecondsChanged: if (pendingSeconds === shownSeconds) pendingSeconds = null
  onMicSourceChanged: if (pendingSource === shownMic) pendingSource = null

  Timer {
    id: pendingTimeout
    interval: 2000
    onTriggered: { root.pendingSeconds = null; root.pendingSource = null }
  }

  // ---------------------------------------------------------------- cursor
  //
  // One flat list, walked with j/k: the two chip rows at the top, then the button,
  // then one row per history entry. Chip rows take h/l rather than j/k, matching
  // every other panel in the shell.
  property bool cursorActive: false
  property int selectedIndex: 0

  readonly property int rowSource: 0
  readonly property int rowClip: 1
  readonly property int rowButton: 2
  readonly property int historyBase: 3
  readonly property int rowCount: historyBase + history.length

  readonly property bool sourceHasCursor: cursorActive && selectedIndex === rowSource
  readonly property bool clipHasCursor: cursorActive && selectedIndex === rowClip
  readonly property bool buttonHasCursor: cursorActive && selectedIndex === rowButton

  function setCursor(index) {
    cursorActive = true
    selectedIndex = Math.max(0, Math.min(rowCount - 1, index))
  }

  function moveCursor(delta) { setCursor(selectedIndex + delta) }

  function clampCursor() {
    if (selectedIndex > rowCount - 1) selectedIndex = Math.max(0, rowCount - 1)
    if (selectedIndex < 0) selectedIndex = 0
  }

  // h/l on the two chip rows, and nothing anywhere else: the button and the
  // history rows have exactly one action each, so a horizontal press there should
  // do nothing rather than something arbitrary.
  function adjustHorizontal(dx) {
    if (selectedIndex === rowSource) setSource(dx > 0)
    else if (selectedIndex === rowClip) stepClip(dx)
  }

  function activateCursor() {
    if (selectedIndex === rowSource) setSource(!shownMic)
    else if (selectedIndex === rowClip) stepClip(1)
    else if (selectedIndex === rowButton) identify()
    else forget(historyIdAt(selectedIndex))
  }

  function historyEntryAt(index) {
    var i = index - historyBase
    return (i >= 0 && i < history.length) ? history[i] : null
  }

  function historyIdAt(index) {
    var entry = historyEntryAt(index)
    return entry ? String(entry.id || "") : ""
  }

  // ---------------------------------------------------------------- actions

  function identify() {
    if (listening) return
    lastError = ""
    listening = true
    elapsedMs = 0
    listenClock.restart()
    identifyProc.command = Model.identifyArgs(helper, Model.sourceAlias(shownMic),
                                              shownSeconds, false)
    identifyProc.running = true
  }

  // Esc during a listen. Killing the helper rather than only clearing the flag:
  // leaving it running means the reply lands minutes later over whatever is on
  // screen by then, and parec keeps the source open until it does.
  function cancel() {
    if (!listening) return
    identifyProc.signal(15)
    listening = false
    listenClock.stop()
  }

  function setSource(mic) {
    if (shownMic === mic) return
    pendingSource = mic
    pendingTimeout.restart()
    Quickshell.execDetached(Model.sourceSettingArgs(moduleName, mic))
  }

  function setClipSeconds(seconds) {
    var next = Model.clampSeconds(seconds)
    if (shownSeconds === next) return
    pendingSeconds = next
    pendingTimeout.restart()
    Quickshell.execDetached(Model.secondsSettingArgs(moduleName, next))
  }

  // Wraps, because the list is three items long: a chip row that stops at the end
  // costs two presses to get back to where one would do.
  function stepClip(direction) {
    var options = Model.CLIP_SECONDS
    var at = options.indexOf(shownSeconds)
    if (at < 0) at = options.indexOf(Model.DEFAULT_SECONDS)
    var next = (at + direction + options.length) % options.length
    setClipSeconds(options[next])
  }

  function refresh() {
    if (historyProc.running) return
    historyProc.command = Model.historyArgs(helper)
    historyProc.running = true
  }

  function forget(id) {
    if (!id) return
    forgetProc.command = Model.forgetArgs(helper, id)
    forgetProc.running = true
  }

  function forgetAll() {
    if (!history.length) return
    forgetProc.command = Model.forgetArgs(helper, "")
    forgetProc.running = true
  }

  function openTrack(track) {
    if (!track) return
    Quickshell.execDetached(["xdg-open", Model.searchUrl(track)])
  }

  function publishResult(raw) {
    listening = false
    listenClock.stop()
    var reply = Model.parseReply(raw)
    result = reply
    lastError = Model.resultKind(reply) === "error" ? Model.replyError(reply) : ""

    // Notify only on a match, and only when the panel is shut — on screen the card
    // *is* the notification, and getting both for one press is noise. This is the
    // whole feedback path for the keybinding case.
    if (!opened) {
      var argv = Model.notifyArgs(reply)
      if (argv) Quickshell.execDetached(argv)
    }

    // The helper writes history itself, so the list is a read rather than a local
    // append — which also means a match found from a keybinding shows up in the
    // panel next time it opens.
    refresh()
  }

  function publishHistory(raw) {
    var reply = Model.parseReply(raw)
    history = Model.historyRows(reply)
    clampCursor()
  }

  // ---------------------------------------------------------------- lifecycle

  // Read the history when the panel opens and not on a timer: nothing changes it
  // but this widget, so polling would be asking a question we already know the
  // answer to. `now` is deliberately not called here either — see the MPRIS note
  // in the helper: it is the fast path *inside* identify, not a status line.
  onOpenedChanged: {
    if (opened) {
      refresh()
      cursorActive = false
      selectedIndex = rowButton
    } else {
      // A failure is not worth carrying to the next open — the next thing anyone
      // does is press the button again, and a stale error above a fresh attempt
      // reads as the attempt failing. A match stays, because it is the answer.
      if (!Model.resultSticky(result)) result = null
      lastError = ""
    }
  }

  Timer {
    id: listenClock
    interval: 100
    repeat: true
    running: false
    onTriggered: {
      root.elapsedMs += interval
      // A listen that has outrun every timeout the helper could impose is a helper
      // that died without printing anything. Without this the panel would say
      // "Listening…" until the shell restarts.
      if (Model.listenExpired(root.elapsedMs)) {
        root.listening = false
        root.lastError = "the helper stopped without answering"
        root.result = null
        stop()
      }
    }
  }

  // ---------------------------------------------------------------- IPC

  IpcHandler {
    target: "nille.listen"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }

    // The reason this plugin has IPC at all: one keybinding, no panel, the answer
    // arrives as a notification. Everything else here is secondary.
    function identify(): void { root.identify() }
    function cancel(): void { root.cancel() }

    // Identify from a named source regardless of the persisted setting, so a
    // second keybinding can cover the other one without a trip through settings.
    function mic(): void { root.identifyFrom(true) }
    function desktop(): void { root.identifyFrom(false) }

    function refresh(): void { root.refresh() }
    function forgetAll(): void { root.forgetAll() }

    // The last answer, for a script or a status bar. Deliberately the parsed
    // fields rather than the helper's raw reply: a caller here wants the track,
    // and the helper is one `scripts/listen history` away for anyone who wants
    // everything.
    function last(): string {
      return JSON.stringify({
        listening: root.listening,
        // "idle" rather than resultKind's answer when nothing has been asked yet.
        // A null result means both "never asked" and "the reply did not parse", and
        // resultKind calls both an error — correct for the second, and a lie to a
        // script that polls this before the first press. The panel draws the
        // difference already; this is the same distinction, spelled for a caller.
        kind: root.result === null && !root.lastError ? "idle" : Model.resultKind(root.result),
        title: root.hasMatch ? Model.trackTitle(root.result.track) : "",
        artist: root.hasMatch ? (root.result.track.artist || "") : "",
        error: root.lastError
      })
    }
  }

  // A one-off identify that ignores the persisted source. Separate from
  // identify() rather than a parameter on it, because every other caller wants
  // the setting and a defaulted argument would make that easy to get wrong.
  function identifyFrom(mic) {
    if (listening) return
    lastError = ""
    listening = true
    elapsedMs = 0
    listenClock.restart()
    identifyProc.command = Model.identifyArgs(helper, Model.sourceAlias(mic),
                                              shownSeconds, false)
    identifyProc.running = true
  }

  // ---------------------------------------------------------------- processes

  Process {
    id: identifyProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.publishResult(text)
    }
    onExited: function(exitCode) {
      // The helper prints JSON and exits 0 for every outcome it can describe,
      // including no match and no source — so a nonzero exit means it never ran
      // and publishResult never fired. Without this the panel says "Listening…"
      // forever over a helper that is already gone.
      //
      // Guarded on `listening` because cancel() kills the process on purpose, and
      // that is not a fault to report.
      if (exitCode !== 0 && root.listening) {
        root.listening = false
        listenClock.stop()
        root.result = null
        root.lastError = "helper not runnable — chmod +x scripts/listen"
      }
    }
  }

  Process {
    id: historyProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.publishHistory(text)
    }
  }

  Process {
    id: forgetProc
    // The reply says only what was removed, so it is dropped and the list is
    // reread — one place decides what the history is.
    onExited: root.refresh()
  }

  // ---------------------------------------------------------------- bar

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Model.barIcon(root.listening, root.hasMatch)
    foreground: root.bar ? root.bar.barForeground : Color.foreground
    tooltipText: {
      if (root.listening) return "Listen — " + Model.phaseLabel(root.phase)
      if (root.hasMatch)
        return "Listen — " + Model.trackTitle(root.result.track)
          + " · " + Model.trackSubtitle(root.result.track)
      return "Listen — identify what is playing"
    }

    // Middle-click identifies without opening the panel, the same gesture the
    // keybinding uses. Right-click is deliberately not bound: there is no second
    // action here worth a hidden button, and the panel is one left-click away.
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.MiddleButton) root.identify()
      else root.toggle()
    }
  }

  // ---------------------------------------------------------------- panel

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(340))
    // The pinned block counts too: it sits outside the ScrollView, so a height
    // asked for the scrolled column alone would leave the panel exactly the pinned
    // block too short and the history permanently scrolling by that much.
    contentHeight: panel.fittedContentHeight(
      pinnedColumn.implicitHeight + Style.spacing.panelGap + panelColumn.implicitHeight,
      Style.space(560))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent

      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        if (dy !== 0) root.moveCursor(dy)
        else if (dx !== 0) root.adjustHorizontal(dx)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      // Esc cancels a listen if one is running and closes otherwise. One key for
      // "stop what is happening", which is what Esc means everywhere else.
      onCloseRequested: root.listening ? root.cancel() : root.close()
      // Tab stays with the bar, as it does in every other panel in the shell.
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: root.forget(root.historyIdAt(root.selectedIndex))
      onTextKey: function(t) {
        var key = t.toLowerCase()
        // Capital X clears the list — the same key as one row, shifted, and it
        // goes through forgetAll() which no-ops on an empty list.
        if (t === "X") root.forgetAll()
        else if (key === "m") root.setSource(!root.shownMic)
        else if (key === "r") root.refresh()
        else if (key === "o") {
          var entry = root.historyEntryAt(root.selectedIndex)
          root.openTrack(entry ? entry : (root.hasMatch ? root.result.track : null))
        }
      }

      // ---------------------------------------------------------------- pinned
      //
      // The hero, the source and clip chips, and the button — everything that is
      // not the history. A sibling of the ScrollView so a long history cannot
      // scroll the button away: it is the one control this panel exists for.
      Column {
        id: pinnedColumn
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Style.spacing.panelGap

        // ---------- Hero: glyph · the answer ----------
        //
        // The result lives in the hero rather than in a card of its own. It is the
        // panel's title as much as its content — there is exactly one answer at a
        // time, and giving it its own section would mean an empty section
        // whenever nothing has been asked yet.
        PanelHero {
          id: heroRow
          width: parent.width
          title: root.listening
            ? Model.phaseLabel(root.phase)
            : (root.result ? Model.resultTitle(root.result) : "Listen")
          meta: root.listening
            ? Model.sourceHint(root.shownMic)
            : (root.result ? Model.resultDetail(root.result) : "What is playing?")
          detail: root.hasMatch ? Model.trackVia(root.result.track) : ""
          foreground: root.foreground
          fontFamily: root.fontFamily

          iconComponent: Component {
            Text {
              text: Model.barIcon(root.listening, root.hasMatch)
              color: Model.resultKind(root.result) === "error" && !root.listening
                ? root.urgent : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.display

              // A pulse rather than a spinner: there is no progress to report
              // through the network half of a listen, and a spinner that stalls at
              // the same speed it spun implies otherwise.
              SequentialAnimation on opacity {
                running: root.listening
                loops: Animation.Infinite
                alwaysRunToEnd: true
                NumberAnimation { to: 0.35; duration: 600; easing.type: Easing.InOutQuad }
                NumberAnimation { to: 1.0; duration: 600; easing.type: Easing.InOutQuad }
              }
              onOpacityChanged: if (!root.listening && opacity !== 1.0) opacity = 1.0
            }
          }

          // A link out on a match, because the panel shows what Shazam said and
          // the next question is always somewhere else — the album, the rest of
          // the artist, a video.
          trailingControl: Component {
            PanelActionButton {
              iconText: "\u{F03CC}"  // md-open-in-new
              tooltipText: "Open in a browser"
              visible: root.hasMatch
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.openTrack(root.result.track)
            }
          }
        }

        // ---------- Progress ----------
        //
        // Fills across the recording and then holds full while the lookup runs.
        // Holding is honest: the clip length is known, the round trip is not.
        Rectangle {
          width: parent.width
          height: Math.max(2, Style.space(3))
          visible: root.listening
          radius: Style.cornerRadius > 0 ? height / 2 : 0
          color: Style.selectedFillFor(root.foreground, root.accent)

          Rectangle {
            width: parent.width * root.progress
            height: parent.height
            radius: parent.radius
            color: root.accent
            Behavior on width { NumberAnimation { duration: 120 } }

            // Full and holding means the clip is recorded and Shazam is thinking.
            // The bar stops being a progress bar at that point and says so by
            // breathing instead of growing.
            SequentialAnimation on opacity {
              running: root.listening && root.phase === "asking"
              loops: Animation.Infinite
              alwaysRunToEnd: true
              NumberAnimation { to: 0.4; duration: 500 }
              NumberAnimation { to: 1.0; duration: 500 }
            }
          }
        }

        // ---------- Source ----------
        CursorSurface {
          id: sourceRow
          width: parent.width
          implicitHeight: sourceGroup.implicitHeight + Style.spacing.controlGap
          hasCursor: root.sourceHasCursor
          foreground: root.foreground
          accent: root.accent
          fill: root.hoverFill
          currentFill: root.selectedFill
          outline: false

          HoverHandler {
            onHoveredChanged: if (hovered) root.setCursor(root.rowSource)
          }

          ButtonGroup {
            id: sourceGroup
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Style.space(6)
            anchors.rightMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.sm
            options: Model.sourceOptions()
            value: Model.sourceAlias(root.shownMic)
            foreground: root.foreground
            accent: root.accent
            background: root.bar ? root.bar.background : Color.background
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            // Not a Tab stop and not on the j/k walk as chips: the row takes the
            // cursor as a unit and h/l moves within it, which is how every other
            // ButtonGroup in the shell's panels behaves.
            focusable: false
            cursorIndex: -1
            onChanged: function(value) { root.setSource(value === "mic") }
          }
        }

        // ---------- Clip length ----------
        CursorSurface {
          id: clipRow
          width: parent.width
          implicitHeight: clipInner.implicitHeight + Style.spacing.controlGap
          hasCursor: root.clipHasCursor
          foreground: root.foreground
          accent: root.accent
          fill: root.hoverFill
          currentFill: root.selectedFill
          outline: false

          HoverHandler {
            onHoveredChanged: if (hovered) root.setCursor(root.rowClip)
          }

          Item {
            id: clipInner
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Style.space(6)
            anchors.rightMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            implicitHeight: clipGroup.implicitHeight

            PanelSectionHeader {
              text: "CLIP"
              foreground: root.foreground
              fontFamily: root.fontFamily
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
            }

            ButtonGroup {
              id: clipGroup
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.sm
              options: Model.clipOptions()
              value: String(root.shownSeconds)
              foreground: root.foreground
              accent: root.accent
              background: root.bar ? root.bar.background : Color.background
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              focusable: false
              cursorIndex: -1
              onChanged: function(value) { root.setClipSeconds(Number(value)) }
            }
          }
        }

        // ---------- The button ----------
        Button {
          id: identifyButton
          width: parent.width
          text: Model.buttonLabel(root.listening)
          iconText: Model.buttonIcon(root.listening)
          bordered: true
          hasCursor: root.buttonHasCursor
          foreground: root.foreground
          accent: root.accent
          fontFamily: root.fontFamily
          // Pressing it mid-listen cancels, which is the only other thing anyone
          // wants from this button while it is busy — and it keeps the one big
          // control from being dead for twelve seconds at a time.
          onClicked: root.listening ? root.cancel() : root.identify()
          onHovered: function(on) { if (on) root.setCursor(root.rowButton) }
        }

        PanelSeparator {
          width: parent.width
          foreground: root.foreground
          visible: root.history.length > 0
        }
      }

      ScrollView {
        id: scrollArea
        anchors.top: pinnedColumn.bottom
        anchors.topMargin: Style.spacing.panelGap
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical.policy: panelColumn.implicitHeight > height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
        Binding {
          target: scrollArea.contentItem
          property: "interactive"
          value: panelColumn.implicitHeight > scrollArea.height
        }

        Column {
          id: panelColumn
          width: scrollArea.availableWidth
          spacing: Style.spacing.rowGap

          // ---------- History ----------
          PanelSectionHeader {
            text: "RECENT"
            foreground: root.foreground
            fontFamily: root.fontFamily
            visible: root.history.length > 0
          }

          Repeater {
            model: root.history
            HistoryRow {
              width: panelColumn.width
              entry: modelData
              rowIndex: root.historyBase + index
            }
          }

          // ---------- Nothing yet ----------
          //
          // Says what the button does rather than "no history": an empty list is
          // the first thing anyone sees, and the useful thing to read there is how
          // to make it non-empty.
          Text {
            width: parent.width
            visible: root.history.length === 0
            wrapMode: Text.WordWrap
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            text: "Nothing identified yet. Press Identify while music is playing — "
              + Model.sourceLabel(Model.sourceAlias(root.shownMic))
              + " is what it will listen to."
          }

          // ---------- Hints ----------
          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            color: root.faint
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            text: Model.panelHints(root.history.length > 0, root.listening).join("  ·  ")
          }
        }
      }
    }
  }

  // One history entry: what it was, when, and the two things you can do with it.
  component HistoryRow: CursorSurface {
    id: historyRow

    required property var entry
    required property int rowIndex

    implicitHeight: historyInner.implicitHeight + Style.spacing.lg
    hasCursor: root.cursorActive && root.selectedIndex === rowIndex
    foreground: root.foreground
    accent: root.accent
    fill: root.hoverFill
    currentFill: root.selectedFill

    // Declared before historyInner so the forget button sits above it and receives
    // its own clicks; this only catches the rest of the row.
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse) root.setCursor(historyRow.rowIndex)
      onClicked: root.openTrack(historyRow.entry)
    }

    Item {
      id: historyInner
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(6)
      implicitHeight: labels.implicitHeight

      Column {
        id: labels
        anchors.left: parent.left
        anchors.right: forgetButton.left
        anchors.rightMargin: Style.spacing.sm
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.spacing.xxs

        Text {
          width: parent.width
          text: Model.historyLabel(historyRow.entry)
          elide: Text.ElideRight
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        Text {
          width: parent.width
          text: Model.historySubtitle(historyRow.entry)
          elide: Text.ElideRight
          visible: text !== ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }

      PanelActionButton {
        id: forgetButton
        iconText: "\u{F01B4}"  // md-delete
        tooltipText: "Forget this"
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: root.forget(String(historyRow.entry.id || ""))
        onHovered: function(on) { if (on) root.setCursor(historyRow.rowIndex) }
      }
    }
  }
}
