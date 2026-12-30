import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

DropPanel {
    id: swWin

    panelWidth: 460
    panelHeight: 580
    rightOffset: 10

    property string ctl: Quickshell.env("HOME") + "/.config/quickshell/software-ctl.py"
    property var apps: []
    property int totalUpdates: 0
    property int repoUpdates: 0
    property int aurUpdates: 0
    property int localUpdates: 0
    property bool checking: false
    property string filter: "apps" // "apps" | "updates"
    property string expandedId: ""
    property bool busy: false
    property string statusText: ""
    property string statusKind: "" // "", "run", "done", "error"
    property string logLine: ""
    property bool _wantFull: false
    property real lastFullCheckMs: 0

    readonly property var filteredApps: {
        var out = [];
        for (let i = 0; i < swWin.apps.length; i++) {
            const a = swWin.apps[i];
            if (swWin.filter === "updates" && !a.hasUpdate) continue;
            out.push(a);
        }
        return out;
    }

    function applyStatus(text) {
        try {
            const d = JSON.parse(text);
            if (d && d.apps) {
                swWin.apps = d.apps;
                swWin.totalUpdates = d.totalUpdates || 0;
                swWin.repoUpdates = d.repoUpdates || 0;
                swWin.aurUpdates = d.aurUpdates || 0;
                swWin.localUpdates = d.localUpdates || 0;
                return true;
            }
        } catch (e) {
            console.warn("software-ctl parse error:", e);
        }
        return false;
    }

    // Event-driven only: no timers. Full (network) checks are TTL-gated.
    function fullStale() {
        return swWin.lastFullCheckMs === 0 || (Date.now() - swWin.lastFullCheckMs > 300000);
    }

    function refreshFullNow() {
        if (fullProc.running) return;
        swWin.checking = true;
        fullProc.running = true;
    }

    // Explicit refresh (button / post-action): instant fast snapshot,
    // then a forced full check chained from fastProc.
    function refreshNow() {
        if (fastProc.running || fullProc.running) return;
        swWin._wantFull = true;
        swWin.checking = true;
        fastProc.running = true;
    }

    function appName(id) {
        for (let i = 0; i < swWin.apps.length; i++)
            if (swWin.apps[i].id === id) return swWin.apps[i].name;
        return id;
    }

    function runAction(cmd, label) {
        if (swWin.busy) return;
        swWin.busy = true;
        swWin.statusKind = "run";
        swWin.statusText = label;
        swWin.logLine = "";
        actionProc.command = cmd;
        actionProc.running = true;
    }

    function runUpdate(id) {
        const label = id === "all" ? "Updating all…" : "Updating " + swWin.appName(id) + "…";
        swWin.runAction(["python3", swWin.ctl, "update", id], label);
    }

    function switchChannel(id, channel) {
        swWin.runAction(["python3", swWin.ctl, "switch-channel", id, channel],
                        "Switching " + swWin.appName(id) + " to " + channel + "…");
    }

    function launchApp(id) {
        Quickshell.execDetached(["python3", swWin.ctl, "launch", id]);
    }

    onOpenChanged: {
        if (open) {
            expandedId = "";
            if (swWin.apps.length === 0) {
                swWin._wantFull = swWin.fullStale();
                swWin.checking = true;
                if (!fastProc.running)
                    fastProc.running = true;
            } else if (swWin.fullStale()) {
                swWin.refreshFullNow();
            }
            // Fresh cache: do nothing (zero work on open).
        }
    }

    Process {
        id: fastProc
        command: ["python3", swWin.ctl, "status", "--fast"]
        stdout: StdioCollector {
            onStreamFinished: {
                swWin.applyStatus(text);
                if (swWin._wantFull && swWin.open) {
                    swWin._wantFull = false;
                    swWin.refreshFullNow();
                } else {
                    swWin._wantFull = false;
                    swWin.checking = false;
                }
            }
        }
        onExited: code => {
            if (code !== 0) console.warn("software-ctl status --fast exited", code);
        }
    }

    Process {
        id: fullProc
        command: ["python3", swWin.ctl, "status"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (swWin.applyStatus(text))
                    swWin.lastFullCheckMs = Date.now();
                swWin.checking = false;
            }
        }
        onExited: code => {
            swWin.checking = false;
            if (code !== 0) console.warn("software-ctl status exited", code);
        }
    }

    Process {
        id: actionProc
        stdout: SplitParser {
            onRead: line => {
                const t = line.trim();
                if (t !== "" && t.indexOf("$ ") !== 0)
                    swWin.logLine = t;
            }
        }
        onExited: code => {
            swWin.busy = false;
            if (code === 0) {
                swWin.statusKind = "done";
                swWin.statusText = "Done";
            } else {
                swWin.statusKind = "error";
                swWin.statusText = "Error (code " + code + ")";
            }
            if (swWin.open) {
                swWin.refreshNow();
            } else {
                swWin.lastFullCheckMs = 0;
            }
        }
    }

    Item {
        anchors.fill: parent

        ColumnLayout {
            anchors.fill: parent
            spacing: 10

            // === HEADER ===
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Text { text: "󰏖"; font.family: Theme.fontFamily; font.pixelSize: 16; font.bold: true; color: Theme.accent }
                Text { text: "Software"; font.family: Theme.fontFamily; font.pixelSize: 13; font.bold: true; color: Theme.text }

                Rectangle {
                    visible: swWin.totalUpdates > 0
                    implicitWidth: updBadgeText.implicitWidth + 12
                    implicitHeight: 18
                    radius: 9
                    color: Theme.danger
                    Text {
                        id: updBadgeText
                        anchors.centerIn: parent
                        text: String(swWin.totalUpdates)
                        font.family: Theme.fontFamily; font.pixelSize: 9; font.bold: true; color: Theme.text
                    }
                }

                Item { Layout.fillWidth: true }

                Text {
                    visible: swWin.checking
                    text: "checking updates…"
                    font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted
                }

                Rectangle {
                    implicitWidth: 26; implicitHeight: 26; radius: 8
                    color: refM.containsMouse ? Theme.surfaceHover : Theme.surfaceTranslucent
                    Behavior on color { ColorAnimation { duration: 140 } }
                    Text {
                        anchors.centerIn: parent; text: "󰑐"
                        font.family: Theme.fontFamily; font.pixelSize: 12
                        color: Theme.textMuted; opacity: swWin.checking ? 0.5 : 1.0
                    }
                    MouseArea {
                        id: refM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: swWin.refreshNow()
                    }
                }

                Rectangle {
                    implicitWidth: updAllText.implicitWidth + 18
                    implicitHeight: 26
                    radius: 8
                    color: Theme.accent
                    opacity: (swWin.busy || swWin.totalUpdates === 0) ? 0.45 : 1.0
                    Behavior on opacity { NumberAnimation { duration: 140 } }
                    Text {
                        id: updAllText
                        anchors.centerIn: parent; text: "Update all"
                        font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.bg
                    }
                    MouseArea {
                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        enabled: !swWin.busy && swWin.totalUpdates > 0
                        onClicked: swWin.runUpdate("all")
                    }
                }
            }

            // === FILTER PILLS ===
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Rectangle {
                    readonly property bool activeF: swWin.filter === "apps"
                    implicitWidth: appsPillText.implicitWidth + 20
                    implicitHeight: 24; radius: 12
                    color: activeF ? Theme.accent : Theme.surfaceTranslucent
                    Behavior on color { ColorAnimation { duration: 140 } }
                    Text {
                        id: appsPillText
                        anchors.centerIn: parent; text: "Apps"
                        font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true
                        color: parent.activeF ? Theme.bg : Theme.textMuted
                    }
                    MouseArea {
                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: swWin.filter = "apps"
                    }
                }

                Rectangle {
                    readonly property bool activeF: swWin.filter === "updates"
                    implicitWidth: updPillText.implicitWidth + 20
                    implicitHeight: 24; radius: 12
                    color: activeF ? Theme.accent : Theme.surfaceTranslucent
                    Behavior on color { ColorAnimation { duration: 140 } }
                    Text {
                        id: updPillText
                        anchors.centerIn: parent; text: "Updates (" + swWin.totalUpdates + ")"
                        font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true
                        color: parent.activeF ? Theme.bg : Theme.textMuted
                    }
                    MouseArea {
                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: swWin.filter = "updates"
                    }
                }

                Item { Layout.fillWidth: true }

                Text {
                    visible: !swWin.checking && swWin.apps.length > 0
                    text: swWin.repoUpdates + " repo · " + swWin.aurUpdates + " AUR"
                          + (swWin.localUpdates > 0 ? " · " + swWin.localUpdates + " local" : "")
                    font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted; opacity: 0.8
                }
            }

            // === APP LIST ===
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true

                ListView {
                    id: appList
                    anchors.fill: parent
                    clip: true
                    spacing: 8
                    model: swWin.filteredApps

                    delegate: Rectangle {
                        id: card
                        required property var modelData
                        readonly property var app: modelData
                        readonly property bool expanded: swWin.expandedId === app.id

                        width: appList.width
                        implicitHeight: cardCol.implicitHeight + 20
                        radius: 14
                        color: Theme.surfaceTranslucent
                        clip: true

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: swWin.expandedId = card.expanded ? "" : card.app.id
                        }

                        ColumnLayout {
                            id: cardCol
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 8

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10

                                Rectangle {
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitWidth: 38; implicitHeight: 38; radius: 11
                                    color: Theme.surface
                                    clip: true

                                    Image {
                                        id: appIcon
                                        anchors.fill: parent
                                        anchors.margins: 3
                                        source: card.app.iconPath ? "file://" + card.app.iconPath : ""
                                        fillMode: Image.PreserveAspectFit
                                        smooth: true
                                        asynchronous: true
                                    }
                                    Text {
                                        visible: !card.app.iconPath || appIcon.status !== Image.Ready
                                        anchors.centerIn: parent
                                        text: card.app.fallbackGlyph || "󰀻"
                                        font.family: Theme.fontFamily; font.pixelSize: 18; color: Theme.accent
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    spacing: 2

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 6

                                        Text {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            elide: Text.ElideRight
                                            text: card.app.name
                                            font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.text
                                        }

                                        Rectangle {
                                            Layout.alignment: Qt.AlignVCenter
                                            implicitWidth: srcText.implicitWidth + 12
                                            implicitHeight: 16; radius: 8
                                            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45)
                                            Text {
                                                id: srcText
                                                anchors.centerIn: parent
                                                text: card.app.source
                                                font.family: Theme.fontFamily; font.pixelSize: 8; font.bold: true; color: Theme.accent
                                            }
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        elide: Text.ElideRight
                                        text: card.app.installed ? card.app.version : "Not installed"
                                        font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted
                                    }

                                    Text {
                                        visible: card.app.hasUpdate
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        elide: Text.ElideRight
                                        text: "→ " + (card.app.latestVersion || "")
                                        font.family: Theme.fontFamily; font.pixelSize: 9; font.bold: true; color: Theme.accent
                                    }
                                }

                                Rectangle {
                                    visible: card.app.hasUpdate
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitWidth: quText.implicitWidth + 16
                                    implicitHeight: 22; radius: 8
                                    color: Theme.accent
                                    opacity: swWin.busy ? 0.5 : 1.0
                                    Text {
                                        id: quText
                                        anchors.centerIn: parent; text: "Update"
                                        font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true; color: Theme.bg
                                    }
                                    MouseArea {
                                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                        enabled: !swWin.busy
                                        onClicked: swWin.runUpdate(card.app.id)
                                    }
                                }

                                Rectangle {
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitWidth: 26; implicitHeight: 26; radius: 8
                                    color: launchM.containsMouse ? Theme.surfaceHover : Theme.surfaceTranslucent
                                    Behavior on color { ColorAnimation { duration: 140 } }
                                    Text {
                                        anchors.centerIn: parent; text: "󰏌"
                                        font.family: Theme.fontFamily; font.pixelSize: 12; color: Theme.accent
                                    }
                                    MouseArea {
                                        id: launchM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                        onClicked: swWin.launchApp(card.app.id)
                                    }
                                }
                            }

                            // === EXPANDED DRAWER ===
                            Item {
                                Layout.fillWidth: true
                                implicitHeight: card.expanded ? drawerCol.implicitHeight : 0
                                clip: true
                                Behavior on implicitHeight {
                                    NumberAnimation {
                                        duration: Theme.durationSpatialFast
                                        easing.type: Easing.Bezier
                                        easing.bezierCurve: Theme.curveSpatial
                                    }
                                }

                                ColumnLayout {
                                    id: drawerCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    spacing: 8

                                    RowLayout {
                                        visible: card.app.availableChannels.length > 0
                                        spacing: 6

                                        Text {
                                            text: "Channel"
                                            font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true; color: Theme.textMuted
                                        }

                                        Repeater {
                                            model: card.app.availableChannels
                                            delegate: Rectangle {
                                                id: chPill
                                                required property string modelData
                                                readonly property bool activeCh: card.app.channel === modelData

                                                implicitWidth: chText.implicitWidth + 20
                                                implicitHeight: 22; radius: 8
                                                color: activeCh ? Theme.accent : Theme.surface
                                                opacity: swWin.busy ? 0.55 : 1.0
                                                Behavior on color { ColorAnimation { duration: 140 } }

                                                Text {
                                                    id: chText
                                                    anchors.centerIn: parent
                                                    text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                    font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true
                                                    color: chPill.activeCh ? Theme.bg : Theme.textMuted
                                                }
                                                MouseArea {
                                                    anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                    enabled: !chPill.activeCh && !swWin.busy
                                                    onClicked: swWin.switchChannel(card.app.id, modelData)
                                                }
                                            }
                                        }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: 28; radius: 9
                                        color: Theme.accent
                                        opacity: swWin.busy ? 0.5 : 1.0

                                        Text {
                                            anchors.centerIn: parent
                                            text: card.app.hasUpdate ? "Update" : "Reinstall"
                                            font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.bg
                                        }
                                        MouseArea {
                                            anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            enabled: !swWin.busy
                                            onClicked: swWin.runUpdate(card.app.id)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Text {
                    anchors.centerIn: parent
                    visible: swWin.checking && swWin.apps.length === 0
                    text: "Loading…"
                    font.family: Theme.fontFamily; font.pixelSize: 11; color: Theme.textMuted
                }
                Text {
                    anchors.centerIn: parent
                    visible: !swWin.checking && swWin.filteredApps.length === 0 && swWin.apps.length > 0
                    text: swWin.filter === "updates" ? "Up to date" : "No apps"
                    font.family: Theme.fontFamily; font.pixelSize: 11; color: Theme.textMuted
                }
            }

            // === LIVE STATUS / LOG FOOTER ===
            Rectangle {
                Layout.fillWidth: true
                visible: swWin.busy || swWin.statusText !== ""
                implicitHeight: footCol.implicitHeight + 16
                radius: 12
                color: Theme.surfaceTranslucent
                border.width: 1
                border.color: swWin.statusKind === "error" ? Theme.danger : Theme.borderTranslucent

                ColumnLayout {
                    id: footCol
                    anchors.fill: parent
                    anchors.margins: 8
                    spacing: 2

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Text {
                            visible: swWin.busy
                            text: "󰑐"
                            font.family: Theme.fontFamily; font.pixelSize: 13; color: Theme.accent
                            RotationAnimation on rotation {
                                running: swWin.busy
                                loops: Animation.Infinite
                                from: 0; to: 360; duration: 900
                            }
                        }
                        Text {
                            visible: !swWin.busy && swWin.statusKind === "done"
                            text: "✓"
                            font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.success
                        }
                        Text {
                            visible: !swWin.busy && swWin.statusKind === "error"
                            text: "✕"
                            font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.danger
                        }
                        Text {
                            Layout.fillWidth: true; Layout.minimumWidth: 0; elide: Text.ElideRight
                            text: swWin.statusText
                            font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true
                            color: swWin.statusKind === "error" ? Theme.danger : Theme.text
                        }
                        Rectangle {
                            visible: !swWin.busy
                            implicitWidth: 22; implicitHeight: 22; radius: 7
                            color: disM.containsMouse ? Theme.surfaceHover : Theme.surfaceTranslucent
                            Behavior on color { ColorAnimation { duration: 140 } }
                            Text {
                                anchors.centerIn: parent; text: "✕"
                                font.family: Theme.fontFamily; font.pixelSize: 10; color: Theme.textMuted
                            }
                            MouseArea {
                                id: disM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    swWin.statusText = "";
                                    swWin.statusKind = "";
                                    swWin.logLine = "";
                                }
                            }
                        }
                    }

                    Text {
                        Layout.fillWidth: true; Layout.minimumWidth: 0; elide: Text.ElideRight
                        visible: swWin.logLine !== ""
                        text: swWin.logLine
                        font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted
                    }
                }
            }
        }
    }
}
