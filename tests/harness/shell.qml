import QtQuick
import Quickshell
import qs.Commons
import qs.Ui

// Standalone harness for developing Panel.qml outside a running Omarchy shell.
//
// The real shell injects `bar`, `moduleName`, and `settings` into each widget and
// hosts it in a bar surface. Here a plain window plays that role, with a StubBar
// supplying exactly the properties qs.Ui components read off the host. That is
// enough to compile the widget, instantiate every component, and identify real
// music against the real helper.
//
//   tests/harness/run
//
// Launch it through that wrapper rather than calling quickshell directly. The
// `qs.Ui` and `qs.Commons` imports above resolve relative to the root QML file's
// directory, so they only load from a file sitting beside a `qs/` directory —
// which this checkout has no way to provide, and which no QML_IMPORT_PATH can
// substitute for. The wrapper builds that level in a temp directory and sets
// LISTEN_DIR, which points the panel's helper at this working tree instead of
// ~/.config/omarchy/plugins/nille.listen. Without it the harness drives the
// installed copy, which is rarely what you want while editing.
ShellRoot {
    id: harness

    Loader {
        id: serviceLoader
        source: Quickshell.env("LISTEN_DIR") + "/Service.qml"
    }

    FloatingWindow {
        id: window
        implicitWidth: 520
        implicitHeight: 220
        color: Color.background
        visible: true

        // Mirrors the subset of Bar's API that qs.Ui components and Panel read.
        // Property names and fallbacks match plugins/bar/Bar.qml.
        QtObject {
            id: stubBar
            property var shell: stubShell

            property string fontFamily: Style.font.family
            property color themeForeground: Color.bar.text
            property color foreground: themeForeground
            property color barForeground: themeForeground
            property bool foregroundAnimationEnabled: true
            property color background: Color.bar.background
            property color urgent: Color.bar.active
            property bool vertical: false
            property int barSize: Style.bar.sizeHorizontal
            property string position: "top"

            // Popout coordination. KeyboardPanel reads `activePopout` and calls
            // request/release on open and close, so these have to exist and behave — a
            // missing `activePopout` assigns undefined to a bool and warns.
            property var activePopout: null

            function requestPopout(owner) {
                if (activePopout === owner)
                    return;
                if (activePopout) {
                    if ("closeForPopoutSwitch" in activePopout)
                        activePopout.closeForPopoutSwitch();
                    else if ("close" in activePopout)
                        activePopout.close();
                }
                activePopout = owner;
            }

            function releasePopout(owner) {
                if (activePopout === owner)
                    activePopout = null;
            }

            // Bar owns tooltips and click routing for its widgets; the harness has no
            // bar chrome, so these are no-ops rather than missing methods.
            function showTooltip(item, text) {
            }
            function hideTooltip(item) {
            }
            function registerClickTarget(item) {
            }
            function unregisterClickTarget(item) {
            }
            function moduleWidgets(name) {
                return [];
            }
            function switchPanelFrom(panel, direction) {
                return false;
            }
        }

        QtObject {
            id: stubShell
            function serviceFor(pluginId) {
                return pluginId === "nille.listen" ? serviceLoader.item : null;
            }
        }

        Text {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.margins: 12
            text: "listen harness — click the music glyph, then Identify"
            color: Color.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            opacity: 0.6
        }

        // Stand-in for the bar strip the widget normally sits in, so the panel anchors
        // and opens the way it will in the real bar.
        Rectangle {
            id: barStrip
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: Style.bar.sizeHorizontal
            color: Color.bar.background

            Loader {
                id: widgetLoader
                anchors.right: parent.right
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                // An absolute path, not "../../Panel.qml". Quickshell's import interceptor
                // blackholes a relative URL that climbs out of the config root — the Loader
                // reports Loader.Error with "qrc:/qs-blackhole: No such file or directory",
                // which reads like a missing Qt resource rather than like a rejected path,
                // and the panel simply never appears. LISTEN_DIR is already the checkout
                // root, and the run wrapper always sets it.
                source: Quickshell.env("LISTEN_DIR") + "/Panel.qml"
                onLoaded: {
                    item.bar = stubBar;
                    item.moduleName = "nille.listen";
                    // Every key the panel reads is set explicitly rather than left to the
                    // schema defaults, so this object matches what the real shell hands over.
                    // Note that neither control can actually persist here: their writes go
                    // out to `omarchy-shell setBarWidget`, which needs a running shell to
                    // answer. The chips still move, because the optimistic override drives
                    // them — and then revert on the 2 s timeout, which is the correct
                    // behavior for a write that never lands.
                    // captureSource, not source — the bar reserves `source` for custom QML
                    // modules and would load the value as a file path. Spelled literally
                    // rather than via Model.SOURCE_KEY so this harness keeps asserting the
                    // real shell's key name instead of agreeing with the panel by
                    // construction.
                    item.settings = {
                        clipSeconds: 12,
                        captureSource: "desktop"
                    };
                }
            }
        }
    }
}
