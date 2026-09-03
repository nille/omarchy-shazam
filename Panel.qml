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
    readonly property string pluginDir: Quickshell.env("LISTEN_DIR") || (Quickshell.env("HOME") + "/.config/omarchy/plugins/nille.listen")
    readonly property string helper: pluginDir + "/scripts/listen"

    // Separate from LISTEN_DIR on purpose. That one is a path a live shell could
    // plausibly inherit from the session; this is a flag nothing but the harness
    // sets, and `quit()` calling Qt.quit() on a stray variable would take down
    // omarchy-shell rather than one widget.
    readonly property bool harness: Quickshell.env("LISTEN_HARNESS") === "1"
    readonly property var recognition: bar && bar.shell && bar.shell.serviceFor ? bar.shell.serviceFor(moduleName) : null
    onRecognitionChanged: {
        if (recognition) {
            recognition.panelOpen = opened;
            recognition.notificationsEnabled = shownNotifications;
        }
    }

    // ---------------------------------------------------------------- theme

    readonly property color foreground: bar ? bar.foreground : Color.foreground
    readonly property color accent: Color.accent
    readonly property color urgent: bar ? bar.urgent : Color.urgent
    readonly property color dim: Qt.darker(foreground, 1.55)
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
    property var history: []
    property var sources: []
    readonly property var result: recognition ? recognition.result : null
    readonly property string lastError: recognition ? recognition.lastError : ""
    readonly property bool listening: recognition ? recognition.listening : false
    readonly property int elapsedMs: recognition ? recognition.elapsedMs : 0
    readonly property int activeSeconds: recognition ? recognition.activeSeconds : Model.DEFAULT_SECONDS
    readonly property bool activeMic: recognition ? recognition.activeMic : false
    readonly property string activeSource: recognition ? recognition.activeSource : "desktop"
    readonly property string phase: recognition ? recognition.phase : "recording"
    readonly property real progress: recognition ? recognition.progress : 0
    readonly property bool hasMatch: Model.resultKind(result) === "match"

    readonly property int clipSeconds: Model.clampSeconds(setting("clipSeconds", Model.DEFAULT_SECONDS))
    readonly property bool micSource: String(setting(Model.SOURCE_KEY, "desktop")) === "mic"
    readonly property string microphoneSource: String(setting(Model.MICROPHONE_KEY, ""))
    readonly property bool notificationsEnabled: setting(Model.NOTIFICATIONS_KEY, true) !== false

    // Optimistic overrides for the persisted controls, covering the round trip
    // out to `omarchy-shell` and back as a settings property change. Fast, but not
    // instant, and a chip that stays put for a beat after being clicked reads as
    // broken. Null means "no override"; cleared as soon as the real setting agrees.
    property var pendingSeconds: null
    property var pendingSource: null
    property var pendingMicrophone: null
    property var pendingNotifications: null
    property var settingsPopupControl: null

    readonly property int shownSeconds: pendingSeconds !== null ? pendingSeconds : clipSeconds
    readonly property bool shownMic: pendingSource !== null ? pendingSource : micSource
    readonly property string configuredMicrophone: pendingMicrophone !== null ? pendingMicrophone : microphoneSource
    readonly property string shownMicrophone: Model.selectedMicrophone(sources, configuredMicrophone)
    readonly property bool shownNotifications: pendingNotifications !== null ? pendingNotifications : notificationsEnabled

    // Guarded on the raw settings rather than on the shown values, which the
    // overrides themselves feed — comparing against those would always agree and
    // never clear.
    onClipSecondsChanged: {
        if (pendingSeconds !== null && pendingSeconds === clipSeconds)
            pendingSeconds = null;
    }
    onMicSourceChanged: {
        if (pendingSource !== null && pendingSource === micSource)
            pendingSource = null;
    }
    onMicrophoneSourceChanged: {
        if (pendingMicrophone !== null && pendingMicrophone === microphoneSource)
            pendingMicrophone = null;
    }
    onNotificationsEnabledChanged: {
        if (pendingNotifications !== null && pendingNotifications === notificationsEnabled)
            pendingNotifications = null;
    }
    onShownNotificationsChanged: {
        if (recognition)
            recognition.notificationsEnabled = shownNotifications;
    }

    Timer {
        id: pendingTimeout
        interval: 2000
        onTriggered: {
            root.pendingSeconds = null;
            root.pendingSource = null;
            root.pendingMicrophone = null;
            root.pendingNotifications = null;
        }
    }

    // ---------------------------------------------------------------- cursor
    //
    // One flat list, walked with j/k: source, microphone, settings, the button,
    // then one row per history entry.
    property bool cursorActive: false
    property int selectedIndex: 0

    readonly property int rowSource: 0
    readonly property int rowMicrophone: 1
    readonly property int rowSettings: 2
    readonly property int rowButton: 3
    readonly property int historyBase: 4
    readonly property int rowCount: historyBase + history.length

    readonly property bool sourceHasCursor: cursorActive && selectedIndex === rowSource
    readonly property bool microphoneHasCursor: cursorActive && selectedIndex === rowMicrophone
    readonly property bool settingsHasCursor: cursorActive && selectedIndex === rowSettings
    readonly property bool buttonHasCursor: cursorActive && selectedIndex === rowButton

    function setCursor(index) {
        cursorActive = true;
        selectedIndex = Math.max(0, Math.min(rowCount - 1, index));
    }

    function moveCursor(delta) {
        setCursor(selectedIndex + delta);
    }

    function clampCursor() {
        if (selectedIndex > rowCount - 1)
            selectedIndex = Math.max(0, rowCount - 1);
        if (selectedIndex < 0)
            selectedIndex = 0;
    }

    // h/l changes the source switch. Other rows have one primary action.
    function adjustHorizontal(dx) {
        if (listening)
            return;
        if (selectedIndex === rowSource)
            setSource(dx > 0);
    }

    function activateCursor() {
        if (selectedIndex === rowSource)
            setSource(!shownMic);
        else if (selectedIndex === rowMicrophone && micDropdown.options.length)
            micDropdown.toggle();
        else if (selectedIndex === rowSettings)
            toggleSettings();
        else if (selectedIndex === rowButton)
            listening ? cancel() : identify();
        else
            openTrack(historyEntryAt(selectedIndex));
    }

    function historyEntryAt(index) {
        var i = index - historyBase;
        return (i >= 0 && i < history.length) ? history[i] : null;
    }

    function historyIdAt(index) {
        var entry = historyEntryAt(index);
        return entry ? String(entry.id || "") : "";
    }

    // ---------------------------------------------------------------- actions

    function beginIdentify(mic, streaming) {
        if (!recognition || listening)
            return;
        recognition.beginIdentify(mic, shownSeconds, shownMicrophone, !!streaming);
    }

    function identify() {
        beginIdentify(shownMic, false);
    }

    function instantIdentify() {
        beginIdentify(shownMic, true);
    }

    function cancel() {
        if (recognition)
            recognition.cancel();
    }

    function setSource(mic) {
        if (listening)
            return;
        if (shownMic === mic)
            return;
        pendingSource = mic;
        pendingTimeout.restart();
        Quickshell.execDetached(Model.sourceSettingArgs(moduleName, mic));
    }

    function setMicrophone(source) {
        if (listening || !source || shownMicrophone === source)
            return;
        pendingMicrophone = source;
        pendingTimeout.restart();
        Quickshell.execDetached(Model.microphoneSettingArgs(moduleName, source));
    }

    function setClipSeconds(seconds) {
        if (listening)
            return;
        var next = Model.clampSeconds(seconds);
        if (shownSeconds === next)
            return;
        pendingSeconds = next;
        pendingTimeout.restart();
        Quickshell.execDetached(Model.secondsSettingArgs(moduleName, next));
    }

    function setNotificationsEnabled(enabled) {
        var next = !!enabled;
        if (shownNotifications === next)
            return;
        pendingNotifications = next;
        pendingTimeout.restart();
        if (recognition)
            recognition.notificationsEnabled = next;
        Quickshell.execDetached(Model.notificationSettingArgs(moduleName, next));
    }

    function toggleSettings() {
        if (!settingsPopupControl)
            return;
        settingsPopupControl.opened ? settingsPopupControl.close() : settingsPopupControl.open();
    }

    // Wraps, because the list is three items long: a chip row that stops at the end
    // costs two presses to get back to where one would do.
    function stepClip(direction) {
        setClipSeconds(Model.nextClipSeconds(shownSeconds, direction));
    }

    function refresh() {
        if (historyProc.running)
            return;
        historyProc.command = Model.historyArgs(helper);
        historyProc.running = true;
    }

    function refreshSources() {
        if (sourcesProc.running)
            return;
        sourcesProc.command = Model.sourcesArgs(helper);
        sourcesProc.running = true;
    }

    function forget(id) {
        if (!id || forgetProc.running)
            return;
        forgetProc.command = Model.forgetArgs(helper, id);
        forgetProc.running = true;
    }

    function forgetAll() {
        if (!history.length || forgetProc.running)
            return;
        forgetProc.command = Model.forgetArgs(helper, "");
        forgetProc.running = true;
    }

    function openTrack(track) {
        if (!track)
            return;
        Quickshell.execDetached(["xdg-open", Model.searchUrl(track)]);
    }

    // Stop the widget from the widget itself, so nobody has to go hunting for a
    // terminal. In the harness that means ending the process; in a real shell it
    // means disabling the plugin, which the shell applies live over IPC — the bar
    // icon and its background service go away without a shell restart.
    function quit() {
        root.close();
        if (harness) {
            Qt.quit();
            return;
        }
        Quickshell.execDetached(["omarchy", "plugin", "disable", root.moduleName]);
    }

    function publishHistory(raw) {
        var reply = Model.parseReply(raw);
        if (reply === null || !reply.ok)
            return;
        history = Model.historyRows(reply);
        clampCursor();
    }

    function publishSources(raw) {
        var reply = Model.parseReply(raw);
        if (reply === null || !reply.ok)
            return;
        sources = Model.sourceRows(reply);
    }

    // ---------------------------------------------------------------- lifecycle

    // Read the history when the panel opens and not on a timer: nothing changes it
    // but this widget, so polling would be asking a question we already know the
    // answer to. `now` is deliberately not called here either — see the MPRIS note
    // in the helper: it is the fast path *inside* identify, not a status line.
    onOpenedChanged: {
        if (recognition)
            recognition.panelOpen = opened;
        if (opened) {
            refresh();
            refreshSources();
            cursorActive = false;
            selectedIndex = rowButton;
        } else {
            if (settingsPopupControl)
                settingsPopupControl.close();
            if (recognition)
                recognition.clearTransient();
        }
    }

    Connections {
        target: root.recognition
        function onHistoryRevisionChanged() {
            root.refresh();
        }
    }

    // ---------------------------------------------------------------- IPC

    IpcHandler {
        target: "nille.listen"

        function open(): void {
            root.open();
        }
        function close(): void {
            root.close();
        }
        function show(): void {
            root.open();
        }
        function hide(): void {
            root.close();
        }
        function toggle(): void {
            root.toggle();
        }

        // The reason this plugin has IPC at all: one keybinding, no panel, the answer
        // arrives as a notification. Everything else here is secondary.
        function identify(): void {
            root.identify();
        }
        function instant(): void {
            root.instantIdentify();
        }
        function cancel(): void {
            root.cancel();
        }

        // Identify from a named source regardless of the persisted setting, so a
        // second keybinding can cover the other one without a trip through settings.
        function mic(): void {
            root.identifyFrom(true);
        }
        function desktop(): void {
            root.identifyFrom(false);
        }

        function refresh(): void {
            root.refresh();
        }
        function forgetAll(): void {
            root.forgetAll();
        }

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
            });
        }
    }

    function identifyFrom(mic) {
        beginIdentify(mic, false);
    }

    // ---------------------------------------------------------------- processes

    Process {
        id: historyProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: root.publishHistory(text)
        }
    }

    Process {
        id: sourcesProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: root.publishSources(text)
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
            if (root.listening)
                return "Omarchy Shazam Widget - " + Model.phaseLabel(root.phase);
            if (root.hasMatch)
                return "Omarchy Shazam Widget - " + Model.trackTitle(root.result.track) + " · " + Model.trackSubtitle(root.result.track);
            return "Omarchy Shazam Widget - left click opens, right click listens instantly";
        }

        // Middle-click runs the configured fixed-length lookup without opening the
        // panel. Right-click uses SongRec's live recognizer and returns on its first
        // match; pressing it again cancels the active lookup.
        onPressed: function (buttonCode) {
            if (buttonCode === Qt.RightButton)
                root.listening ? root.cancel() : root.instantIdentify();
            else if (buttonCode === Qt.MiddleButton)
                root.identify();
            else
                root.toggle();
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
        contentHeight: panel.fittedContentHeight(pinnedColumn.implicitHeight + Style.spacing.panelGap + panelColumn.implicitHeight, Style.space(560))

        PanelKeyCatcher {
            id: keyCatcher
            anchors.fill: parent
            blocked: micDropdown.popupOpen || (root.settingsPopupControl && root.settingsPopupControl.opened)

            onMoveRequested: function (dx, dy) {
                if (!root.cursorActive) {
                    root.cursorActive = true;
                    return;
                }
                if (dy !== 0)
                    root.moveCursor(dy);
                else if (dx !== 0)
                    root.adjustHorizontal(dx);
            }
            onActivateRequested: if (root.cursorActive)
                root.activateCursor()
            // Esc cancels a listen if one is running and closes otherwise. One key for
            // "stop what is happening", which is what Esc means everywhere else.
            onCloseRequested: root.listening ? root.cancel() : root.close()
            // Tab stays with the bar, as it does in every other panel in the shell.
            onTabRequested: function (direction) {
                root.switchPanel(direction);
            }
            onDeleteRequested: if (!root.listening)
                root.forget(root.historyIdAt(root.selectedIndex))
            onTextKey: function (t) {
                var key = t.toLowerCase();
                if (key === "m")
                    root.setSource(!root.shownMic);
                else if (key === "r")
                    root.refresh();
                else if (key === "s")
                    root.toggleSettings();
                else if (key === "o") {
                    var entry = root.historyEntryAt(root.selectedIndex);
                    root.openTrack(entry ? entry : (root.hasMatch ? root.result.track : null));
                }
            }

            // ---------------------------------------------------------------- pinned
            //
            // The hero, source controls and button — everything that is not history.
            // A sibling of the ScrollView so a long history cannot scroll the primary
            // action away.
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
                    title: root.listening ? Model.phaseLabel(root.phase) : (root.result ? Model.resultTitle(root.result) : "Omarchy Shazam Widget")
                    meta: root.listening ? (root.activeMic ? "Listening to " + Model.microphoneLabel(root.sources, root.activeSource) : Model.sourceHint(false)) : (root.result ? Model.resultMeta(root.result) : "What is playing?")
                    detail: ""
                    foreground: root.foreground
                    fontFamily: root.fontFamily

                    iconComponent: Component {
                        Item {
                            implicitWidth: Style.space(48)
                            implicitHeight: Style.space(48)

                            Image {
                                id: artwork
                                anchors.fill: parent
                                source: root.hasMatch && root.recognition ? root.recognition.artworkSource : ""
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                                cache: false
                                visible: status === Image.Ready
                            }

                            Text {
                                anchors.centerIn: parent
                                visible: !artwork.visible
                                text: Model.barIcon(root.listening, root.hasMatch)
                                color: Model.resultKind(root.result) === "error" && !root.listening ? root.urgent : root.foreground
                                font.family: root.fontFamily
                                font.pixelSize: Style.font.display
                            }

                            // A pulse rather than a spinner: there is no progress to report
                            // through the network half of a listen, and a spinner that stalls at
                            // the same speed it spun implies otherwise.
                            SequentialAnimation on opacity {
                                running: root.listening
                                loops: Animation.Infinite
                                alwaysRunToEnd: true
                                NumberAnimation {
                                    to: 0.35
                                    duration: 600
                                    easing.type: Easing.InOutQuad
                                }
                                NumberAnimation {
                                    to: 1.0
                                    duration: 600
                                    easing.type: Easing.InOutQuad
                                }
                            }
                            onOpacityChanged: if (!root.listening && opacity !== 1.0)
                                opacity = 1.0
                        }
                    }

                    // A link out on a match, because the panel shows what Shazam said and
                    // the next question is always somewhere else — the album, the rest of
                    // the artist, a video.
                    trailingControl: Component {
                        Row {
                            spacing: Style.spacing.xs

                            PanelActionButton {
                                iconText: "\u{F03CC}"  // md-open-in-new
                                tooltipText: "Open in a browser"
                                visible: root.hasMatch && !root.listening
                                foreground: root.foreground
                                fontFamily: root.fontFamily
                                onClicked: root.openTrack(root.result.track)
                            }

                            PanelActionButton {
                                id: settingsAction
                                iconText: "\u{F0493}"  // md-cog
                                tooltipText: "Recognition settings"
                                hasCursor: root.settingsHasCursor
                                foreground: root.foreground
                                fontFamily: root.fontFamily
                                onHovered: function (on) {
                                    if (on)
                                        root.setCursor(root.rowSettings);
                                }
                                onClicked: root.toggleSettings()

                                Popup {
                                    id: settingsPopup
                                    x: settingsAction.width - width
                                    y: settingsAction.height + Style.spacing.xs
                                    width: Style.space(280)
                                    padding: Style.spacing.md
                                    focus: true
                                    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
                                    onOpened: clipGroup.forceActiveFocus()
                                    onClosed: Qt.callLater(function () {
                                        keyCatcher.forceActiveFocus();
                                    })
                                    Component.onCompleted: root.settingsPopupControl = settingsPopup
                                    Component.onDestruction: {
                                        if (root.settingsPopupControl === settingsPopup)
                                            root.settingsPopupControl = null;
                                    }

                                    background: BorderSurface {
                                        color: Color.popups.background
                                        borderSpec: Border.controlSpec("normal", root.foreground, root.accent)
                                        radius: Style.cornerRadius
                                    }

                                    contentItem: Column {
                                        id: settingsColumn
                                        spacing: Style.spacing.md

                                        PanelSectionHeader {
                                            text: "RECOGNITION SETTINGS"
                                            foreground: root.foreground
                                            fontFamily: root.fontFamily
                                        }

                                        Item {
                                            width: parent.width
                                            implicitHeight: Math.max(clipSettingsLabel.implicitHeight, clipGroup.implicitHeight)

                                            Text {
                                                id: clipSettingsLabel
                                                anchors.left: parent.left
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "Clip length"
                                                color: root.foreground
                                                font.family: root.fontFamily
                                                font.pixelSize: Style.font.bodySmall
                                            }

                                            ButtonGroup {
                                                id: clipGroup
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                enabled: !root.listening
                                                opacity: enabled ? 1 : 0.5
                                                spacing: Style.spacing.sm
                                                options: Model.clipOptions(root.shownSeconds)
                                                value: String(root.shownSeconds)
                                                foreground: root.foreground
                                                accent: root.accent
                                                background: Color.popups.background
                                                fontFamily: root.fontFamily
                                                fontSize: Style.font.caption
                                                onChanged: function (value) {
                                                    root.setClipSeconds(Number(value));
                                                }
                                            }
                                        }

                                        Toggle {
                                            width: parent.width
                                            label: "Notifications"
                                            checked: root.shownNotifications
                                            foreground: root.foreground
                                            accent: root.accent
                                            fontFamily: root.fontFamily
                                            onClicked: root.setNotificationsEnabled(!root.shownNotifications)
                                        }
                                    }
                                }
                            }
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
                        Behavior on width {
                            NumberAnimation {
                                duration: 120
                            }
                        }

                        // Full and holding means the clip is recorded and Shazam is thinking.
                        // The bar stops being a progress bar at that point and says so by
                        // breathing instead of growing.
                        SequentialAnimation on opacity {
                            running: root.listening && root.phase === "asking"
                            loops: Animation.Infinite
                            alwaysRunToEnd: true
                            NumberAnimation {
                                to: 0.4
                                duration: 500
                            }
                            NumberAnimation {
                                to: 1.0
                                duration: 500
                            }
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
                    enabled: !root.listening
                    opacity: enabled ? 1 : 0.5

                    HoverHandler {
                        onHoveredChanged: if (hovered)
                            root.setCursor(root.rowSource)
                    }

                    Row {
                        id: sourceGroup
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: Style.space(6)
                        anchors.rightMargin: Style.space(6)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.spacing.sm

                        readonly property var options: Model.sourceOptions()

                        Repeater {
                            model: sourceGroup.options

                            delegate: Button {
                                required property var modelData
                                required property int index

                                width: (sourceGroup.width - sourceGroup.spacing) / 2
                                text: String(modelData.label)
                                iconText: String(modelData.icon || "")
                                tooltipText: String(modelData.tooltip || "")
                                selected: String(modelData.value) === Model.sourceAlias(root.shownMic)
                                bordered: true
                                foreground: root.foreground
                                background: root.bar ? root.bar.background : Color.background
                                accent: root.accent
                                fontFamily: root.fontFamily
                                fontSize: Style.font.caption
                                onClicked: root.setSource(String(modelData.value) === "mic")
                                onHovered: function (on) {
                                    if (on)
                                        root.setCursor(root.rowSource);
                                }
                            }
                        }
                    }
                }

                // ---------- Microphone input ----------
                CursorSurface {
                    id: microphoneRow
                    width: parent.width
                    implicitHeight: microphoneInner.implicitHeight + Style.spacing.controlGap
                    hasCursor: root.microphoneHasCursor
                    foreground: root.foreground
                    accent: root.accent
                    fill: root.hoverFill
                    currentFill: root.selectedFill
                    outline: false
                    enabled: !root.listening && micDropdown.options.length > 0
                    opacity: enabled ? 1 : 0.5

                    HoverHandler {
                        onHoveredChanged: if (hovered)
                            root.setCursor(root.rowMicrophone)
                    }

                    Item {
                        id: microphoneInner
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: Style.space(6)
                        anchors.rightMargin: Style.space(6)
                        anchors.verticalCenter: parent.verticalCenter
                        implicitHeight: micDropdown.implicitHeight

                        PanelSectionHeader {
                            id: microphoneHeader
                            text: "MIC INPUT"
                            foreground: root.foreground
                            fontFamily: root.fontFamily
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Dropdown {
                            id: micDropdown
                            anchors.left: microphoneHeader.right
                            anchors.leftMargin: Style.spacing.md
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            showLabel: false
                            options: Model.microphoneOptions(root.sources)
                            value: root.shownMicrophone
                            hasCursor: root.microphoneHasCursor
                            foreground: root.foreground
                            background: root.bar ? root.bar.background : Color.background
                            accent: root.accent
                            fontFamily: root.fontFamily
                            onChanged: function (value) {
                                root.setMicrophone(value);
                            }
                            onHovered: function (on) {
                                if (on)
                                    root.setCursor(root.rowMicrophone);
                            }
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
                    onHovered: function (on) {
                        if (on)
                            root.setCursor(root.rowButton);
                    }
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
                    Item {
                        width: parent.width
                        implicitHeight: Math.max(recentHeader.implicitHeight, clearHistory.implicitHeight)
                        visible: root.history.length > 0

                        PanelSectionHeader {
                            id: recentHeader
                            text: "RECENT"
                            foreground: root.foreground
                            fontFamily: root.fontFamily
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        PanelActionButton {
                            id: clearHistory
                            iconText: "\u{F01B4}"  // md-delete
                            tooltipText: "Clear history"
                            anchors.right: parent.right
                            anchors.rightMargin: Style.space(6)
                            anchors.verticalCenter: parent.verticalCenter
                            foreground: root.foreground
                            fontFamily: root.fontFamily
                            onClicked: root.forgetAll()
                        }
                    }

                    Repeater {
                        model: root.history.length
                        HistoryRow {
                            width: panelColumn.width
                        }
                    }

                    // ---------- Nothing yet ----------
                    Text {
                        width: parent.width
                        visible: root.history.length === 0
                        wrapMode: Text.WordWrap
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        text: "No recent matches."
                    }

                    // ---------- Quit ----------
                    Item {
                        width: parent.width
                        implicitHeight: quitButton.implicitHeight

                        Button {
                            id: quitButton
                            anchors.right: parent.right
                            text: "Quit"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            fontFamily: root.fontFamily
                            tooltipText: root.harness ? "Exit the harness" : "Disable the Shazam widget"
                            onClicked: root.quit()
                        }
                    }
                }
            }
        }
    }

    // One history entry: what it was, when, and the two things you can do with it.
    component HistoryRow: CursorSurface {
        id: historyRow

        required property int index
        readonly property var entry: root.history[index]
        readonly property int rowIndex: root.historyBase + index
        objectName: "historyRow-" + index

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
            onContainsMouseChanged: if (containsMouse)
                root.setCursor(historyRow.rowIndex)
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
                    objectName: "historyTitle-" + historyRow.index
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
                onHovered: function (on) {
                    if (on)
                        root.setCursor(historyRow.rowIndex);
                }
            }
        }
    }
}
