import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

Item {
    id: root

    property var shell: null
    property var manifest: null
    property var settings: ({})
    property bool panelOpen: false
    property bool notificationsEnabled: true

    property var result: null
    property string lastError: ""
    property bool listening: false
    property bool streaming: false
    property bool discardReply: false
    property int elapsedMs: 0
    property int activeSeconds: Model.DEFAULT_SECONDS
    property bool activeMic: false
    property string activeSource: "desktop"
    property int historyRevision: 0
    property string artworkSource: ""
    property var pendingNotification: null

    readonly property string pluginDir: Quickshell.env("LISTEN_DIR") || (Quickshell.env("HOME") + "/.config/omarchy/plugins/nille.listen")
    readonly property string helper: pluginDir + "/scripts/listen"
    readonly property string cacheDir: Quickshell.env("HOME") + "/.cache/omarchy-shazam-widget"
    readonly property string coverPath: cacheDir + "/cover.jpg"
    readonly property string phase: streaming ? "streaming" : Model.listenPhase(elapsedMs, activeSeconds)
    readonly property real progress: Model.progressFraction(elapsedMs, activeSeconds)

    function beginIdentify(mic, seconds, microphone, live) {
        if (listening || identifyProc.running)
            return;
        lastError = "";
        result = null;
        artworkSource = "";
        activeMic = !!mic;
        activeSource = activeMic ? String(microphone || "mic") : "desktop";
        activeSeconds = Model.clampSeconds(seconds);
        streaming = !!live;
        discardReply = false;
        listening = true;
        elapsedMs = 0;
        listenClock.restart();
        identifyProc.command = Model.identifyArgs(helper, activeSource, activeSeconds, activeMic, streaming);
        identifyProc.running = true;
    }

    function cancel() {
        if (!listening && !identifyProc.running)
            return;
        discardReply = true;
        if (identifyProc.running)
            identifyProc.signal(15);
        listening = false;
        streaming = false;
        listenClock.stop();
    }

    function clearTransient() {
        if (!Model.resultSticky(result))
            result = null;
        lastError = "";
    }

    function publishResult(raw) {
        if (discardReply)
            return;
        listening = false;
        streaming = false;
        listenClock.stop();
        var reply = Model.parseReply(raw);
        result = reply;
        lastError = Model.resultKind(reply) === "error" ? Model.replyError(reply) : "";
        historyRevision++;
        publishArtwork(reply);
    }

    function publishArtwork(reply) {
        if (Model.resultKind(reply) === "match" && Model.trackHasArt(reply.track)) {
            pendingNotification = panelOpen || !notificationsEnabled ? null : reply;
            coverProc.command = ["curl", "-fsS", "--proto", "=https", "--max-filesize", "5242880", "--max-time", "8", "-o", coverPath, String(reply.track.art)];
            coverProc.running = true;
            return;
        }
        if (!panelOpen && notificationsEnabled)
            Quickshell.execDetached(Model.notifyArgs(reply, ""));
    }

    Timer {
        id: listenClock
        interval: 100
        repeat: true
        onTriggered: {
            root.elapsedMs += interval;
            if (Model.listenExpired(root.elapsedMs)) {
                root.discardReply = true;
                if (identifyProc.running)
                    identifyProc.signal(15);
                root.listening = false;
                root.streaming = false;
                root.lastError = "the helper stopped without answering";
                root.result = null;
                stop();
            }
        }
    }

    Process {
        id: identifyProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: root.publishResult(text)
        }
        onExited: function (exitCode) {
            if (exitCode !== 0 && root.listening && !root.discardReply) {
                root.listening = false;
                root.streaming = false;
                listenClock.stop();
                root.result = null;
                root.lastError = "helper not runnable - chmod +x scripts/listen";
            }
        }
    }

    Process {
        id: coverProc
        onExited: function (exitCode) {
            var reply = root.pendingNotification;
            root.pendingNotification = null;
            var image = "";
            if (exitCode === 0) {
                image = root.coverPath;
                root.artworkSource = "file://" + root.coverPath + "?v=" + Date.now();
            }
            if (reply && root.notificationsEnabled)
                Quickshell.execDetached(Model.notifyArgs(reply, image));
        }
    }

    Component.onCompleted: Quickshell.execDetached(["mkdir", "-p", cacheDir])
    Component.onDestruction: cancel()
}
