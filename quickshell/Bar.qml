import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.SystemTray
import Quickshell.Services.UPower
import Quickshell.Services.Mpris
import Quickshell.Widgets

PanelWindow {
    id: barWin

    signal toggleCalendar()
    signal toggleBattery()
    signal toggleMonitor()
    signal toggleHome()
    signal toggleMedia()
    signal toggleAi()
    signal toggleSoftware()

    property bool trayExpanded: false
    property bool leftAttached: false
    property bool rightAttached: false
    property int ramPct: 0
    property var cavaBars: [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]

    // Brief mini media-action feedback icon to the LEFT of Media Viewer
    property string mediaActionIcon: ""
    property bool mediaActionVisible: false

    function showMediaAction(act) {
        if (act === "next") mediaActionIcon = "󰒭";
        else if (act === "prev") mediaActionIcon = "󰒮";
        else mediaActionIcon = barWin.musicPlaying ? "󰏤" : "󰐊";
        mediaActionVisible = true;
        mediaActionTimer.restart();
    }

    Timer {
        id: mediaActionTimer
        interval: 1150
        onTriggered: barWin.mediaActionVisible = false
    }

    anchors {
        top: true
        left: true
        right: true
    }

    margins {
        // 6px above the bar == 6px below it to the window (bar bottom =
        // 6+38=44; window top y=50 = margin 6 + exclusiveZone 38 + niri gap 6)
        top: 6
        left: 10
        right: 10
    }

    implicitHeight: 38
    exclusiveZone: 38
    WlrLayershell.namespace: "quickshell-bar"
    color: "transparent"

    readonly property string activeIconSource: {
        const id = NiriState.activeAppId;
        if (!id || id === "") return "";
        if (id === "tldraw-studio" || id === "draw") return "file:///home/diegral/Projects/tldraw-studio/icon.svg";
        const entry = DesktopEntries.heuristicLookup(id);
        if (entry && entry.icon) {
            if (entry.icon.startsWith("/")) return "file://" + entry.icon;
            return Quickshell.iconPath(entry.icon, true);
        }
        return Quickshell.iconPath(id.toLowerCase(), true);
    }

    // Music-only MPRIS filter (Spotifast, ZapFast, Spotify, etc. — ignores browser videos!)
    function isMusicPlayer(p) {
        if (!p) return false;
        const id = ((p.identity || "") + " " + (p.dbusName || "") + " " + (p.desktopEntry || "")).toLowerCase();
        if (id.indexOf("chrom") !== -1 || id.indexOf("ardia") !== -1 || id.indexOf("firefox") !== -1 || id.indexOf("brave") !== -1 || id.indexOf("zen") !== -1 || id.indexOf("mpv") !== -1 || id.indexOf("vlc") !== -1) return false;
        return (id.indexOf("spotifast") !== -1 || id.indexOf("zapfast") !== -1 || id.indexOf("spotify") !== -1 || id.indexOf("mpd") !== -1 || id.indexOf("music") !== -1 || id.indexOf("cider") !== -1 || id.indexOf("amberol") !== -1 || id.indexOf("rhythmbox") !== -1);
    }

    readonly property var activeMedia: {
        const list = Mpris.players.values;
        if (!list || list.length === 0) return null;
        let firstMusic = null;
        for (let i = 0; i < list.length; i++) {
            if (!isMusicPlayer(list[i])) continue;
            if (list[i].playbackState === MprisPlaybackState.Playing) return list[i];
            if (!firstMusic && (list[i].trackTitle || "") !== "") firstMusic = list[i];
        }
        return firstMusic;
    }

    readonly property bool musicPlaying: activeMedia !== null && activeMedia.playbackState === MprisPlaybackState.Playing

    // Lightweight Cava visualizer — ONLY runs when music is actively playing,
    // and scoped to that music player's own audio stream (cava-music.py
    // resolves its PipeWire node), not the whole-system monitor.
    Process {
        id: cavaProc
        command: ["python3", Quickshell.env("HOME") + "/.config/quickshell/cava-music.py"]
        running: barWin.musicPlaying
        stdout: SplitParser {
            onRead: line => {
                const raw = line.trim().split(";");
                const vals = [];
                for (let i = 0; i < 16; i++) {
                    vals.push(i < raw.length ? (parseInt(raw[i]) || 0) : 0);
                }
                barWin.cavaBars = vals;
            }
        }
    }

    readonly property var bat: UPower.displayDevice
    readonly property int batPct: bat && bat.ready ? Math.round(bat.percentage * 100) : 100
    readonly property bool batCharging: bat && bat.ready && (bat.state === UPowerDeviceState.Charging || bat.state === UPowerDeviceState.FullyCharged)

    Timer {
        interval: 4000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: ramProc.running = true
    }

    Process {
        id: ramProc
        command: ["bash", "-c", "awk '/MemTotal/{t=$2} /MemAvailable/{a=$2} END{if(t>0) printf \"%d\", (t-a)*100/t; else print 0}' /proc/meminfo"]
        stdout: SplitParser {
            onRead: line => {
                const v = parseInt(line.trim());
                if (!isNaN(v)) barWin.ramPct = v;
            }
        }
    }

    readonly property var enMonths: ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    property string timeStr: ""
    property string dateStr: ""

    function updateClock() {
        const now = new Date();
        let h = now.getHours();
        const suffix = h >= 12 ? "PM" : "AM";
        h = h % 12;
        if (h === 0) h = 12;
        timeStr = h + ":" + String(now.getMinutes()).padStart(2, "0") + " " + suffix;
        dateStr = enMonths[now.getMonth()] + " " + now.getDate();
    }

    Component.onCompleted: updateClock()

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: barWin.updateClock()
    }

    Item {
        anchors.fill: parent

        Canvas {
            id: barBg
            anchors.fill: parent
            antialiasing: true

            onPaint: {
                var ctx = getContext("2d");
                var w = width, h = height, r = 12;
                var bl = barWin.leftAttached ? 0 : r;
                var br = barWin.rightAttached ? 0 : r;
                ctx.reset();
                if (w <= 0 || h <= 0) return;

                ctx.beginPath();
                ctx.moveTo(r, 0);
                ctx.lineTo(w - r, 0);
                ctx.quadraticCurveTo(w, 0, w, r);
                ctx.lineTo(w, h - br);
                if (br > 0) ctx.quadraticCurveTo(w, h, w - br, h);
                ctx.lineTo(bl, h);
                if (bl > 0) ctx.quadraticCurveTo(0, h, 0, h - bl);
                ctx.lineTo(0, r);
                ctx.quadraticCurveTo(0, 0, r, 0);
                ctx.closePath();

                ctx.fillStyle = Theme.bgTranslucent;
                ctx.fill();
            }

            Connections { target: Theme; function onBgTranslucentChanged() { barBg.requestPaint(); } }
            Connections { target: barWin; function onLeftAttachedChanged() { barBg.requestPaint(); } }
            Connections { target: barWin; function onRightAttachedChanged() { barBg.requestPaint(); } }
        }

        // === LEFT: Compact Battery + Workspace Dots + Active App Icon + Collapsible System Tray ===
        RowLayout {
            anchors.left: parent.left
            anchors.leftMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8

            // Compact Horizontal Battery Icon (Far Left)
            Rectangle {
                implicitWidth: 34; implicitHeight: 24; radius: 7
                color: batMouse.containsMouse ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.08) : "transparent"
                Behavior on color { ColorAnimation { duration: 140 } }

                RowLayout {
                    anchors.centerIn: parent
                    spacing: 1

                    Rectangle {
                        implicitWidth: 26; implicitHeight: 13
                        radius: 3.5; clip: true
                        color: Theme.bg
                        border.width: 1.1
                        border.color: barWin.batCharging ? Theme.success : (barWin.batPct <= 20 ? Theme.danger : Theme.accent)

                        Rectangle {
                            anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom
                            anchors.margins: 1.2; radius: 2
                            width: Math.max(0, (parent.width - 2.4) * Math.min(1, barWin.batPct / 100))
                            color: barWin.batCharging ? Qt.rgba(Theme.success.r, Theme.success.g, Theme.success.b, 0.38) : (barWin.batPct <= 20 ? Qt.rgba(Theme.danger.r, Theme.danger.g, Theme.danger.b, 0.40) : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.34))
                            Behavior on width { NumberAnimation { duration: 300 } }
                        }

                        Text {
                            anchors.centerIn: parent
                            text: String(barWin.batPct)
                            font.family: Theme.fontFamily; font.pixelSize: 8; font.bold: true
                            color: Theme.text
                        }
                    }

                    Rectangle {
                        implicitWidth: 2; implicitHeight: 5; radius: 1
                        color: barWin.batCharging ? Theme.success : (barWin.batPct <= 20 ? Theme.danger : Theme.accent)
                    }
                }

                MouseArea { id: batMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleBattery() }
            }

            Rectangle { width: 1; height: 14; color: Theme.borderTranslucent }

            RowLayout {
                spacing: 6
                Repeater {
                    model: NiriState.workspaces
                    delegate: Rectangle {
                        required property var modelData
                        readonly property bool active: modelData.is_active || modelData.is_focused
                        implicitWidth: active ? 22 : 7
                        implicitHeight: 7
                        radius: 4
                        color: active ? Theme.accent : Qt.rgba(Theme.textMuted.r, Theme.textMuted.g, Theme.textMuted.b, 0.45)
                        Behavior on implicitWidth { NumberAnimation { duration: Theme.durationSpatialFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
                        Behavior on color { ColorAnimation { duration: Theme.durationEffects } }
                        MouseArea { anchors.fill: parent; anchors.margins: -5; cursorShape: Qt.PointingHandCursor; onClicked: NiriState.focusWorkspace(modelData.idx) }
                    }
                }
            }

            Rectangle { visible: barWin.activeIconSource !== ""; width: 1; height: 14; color: Theme.borderTranslucent }

            Item {
                visible: barWin.activeIconSource !== ""
                implicitWidth: 20; implicitHeight: 20
                IconImage { anchors.centerIn: parent; implicitSize: 17; source: barWin.activeIconSource }
            }

            RowLayout {
                spacing: 4
                Rectangle {
                    implicitWidth: 22; implicitHeight: 22; radius: 7
                    color: trayHover.containsMouse ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.08) : "transparent"
                    Behavior on color { ColorAnimation { duration: 120 } }
                    Text { anchors.centerIn: parent; text: barWin.trayExpanded ? "󰅁" : "󰅂"; font.family: Theme.fontFamily; font.pixelSize: 14; color: barWin.trayExpanded ? Theme.accent : Theme.textMuted }
                    MouseArea { id: trayHover; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: barWin.trayExpanded = !barWin.trayExpanded }
                }

                Item {
                    visible: opacity > 0.01 && SystemTray.items.values.length > 0
                    opacity: barWin.trayExpanded ? 1.0 : 0.0
                    implicitHeight: 22
                    implicitWidth: barWin.trayExpanded ? (trayRow.implicitWidth + 8) : 0
                    clip: true
                    Behavior on implicitWidth { NumberAnimation { duration: Theme.durationSpatialFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
                    Behavior on opacity { NumberAnimation { duration: Theme.durationEffectsFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }

                    RowLayout {
                        id: trayRow
                        anchors.centerIn: parent; spacing: 8
                        Repeater {
                            model: SystemTray.items
                            delegate: Item {
                                id: trayItem
                                required property var modelData
                                implicitWidth: 18; implicitHeight: 18
                                IconImage { anchors.centerIn: parent; implicitSize: 15; source: modelData.icon }
                                MouseArea {
                                    anchors.fill: parent; acceptedButtons: Qt.LeftButton | Qt.RightButton; cursorShape: Qt.PointingHandCursor
                                    onClicked: mouse => {
                                        if (mouse.button === Qt.RightButton && modelData.hasMenu) {
                                            const pt = trayItem.mapToItem(null, 0, trayItem.height + 6);
                                            modelData.display(barWin, Math.round(pt.x), Math.round(pt.y));
                                        } else if (mouse.button === Qt.LeftButton) modelData.activate();
                                        else modelData.secondaryActivate();
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // === CENTER: Single-Line Clock — Date (left) · Time (right) ===
        Rectangle {
            anchors.centerIn: parent
            implicitHeight: 34
            implicitWidth: clkCol.implicitWidth + 16
            radius: 8
            color: clkMouse.containsMouse ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.08) : "transparent"
            Behavior on color { ColorAnimation { duration: 140 } }

            RowLayout {
                id: clkCol
                anchors.centerIn: parent; spacing: 10
                Text { text: barWin.dateStr; font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.accent }
                Text { text: barWin.timeStr; font.family: Theme.fontFamily; font.pixelSize: 13; font.bold: true; color: Theme.text }
            }
            MouseArea { id: clkMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleCalendar() }
        }

        // === RIGHT: [Media Action Feedback] · [Music-Only Media + Cava BG] · [Compact RAM Chip] · [Home Gear] ===
        RowLayout {
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            spacing: 7

            // Mini Media Action Feedback Icon (Play/Pause/Next/Prev) to the left of Media Viewer
            Item {
                visible: opacity > 0.01
                opacity: barWin.mediaActionVisible ? 1.0 : 0.0
                implicitWidth: barWin.mediaActionVisible ? 22 : 0
                implicitHeight: 22
                clip: true

                Behavior on implicitWidth { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }

                Rectangle {
                    anchors.centerIn: parent
                    width: 22; height: 22; radius: 7
                    color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.22)
                    border.width: 1
                    border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.65)
                    scale: barWin.mediaActionVisible ? 1.0 : 0.72
                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                    Text {
                        anchors.centerIn: parent
                        text: barWin.mediaActionIcon
                        font.family: Theme.fontFamily
                        font.pixelSize: 12
                        color: Theme.accent
                    }
                }
            }

            // Music-Only Ghost Media Viewer with Cava Visualizer BEHIND thumbnail & title
            Item {
                visible: barWin.activeMedia !== null
                implicitHeight: 26
                implicitWidth: Math.min(185, mediaRow.implicitWidth + 14)
                clip: true

                // Subtle Cava Audio Visualizer bars seamlessly BEHIND thumbnail & title
                Row {
                    visible: barWin.musicPlaying
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.leftMargin: 4
                    anchors.rightMargin: 4
                    height: 22
                    spacing: 2

                    Repeater {
                        model: 16
                        delegate: Rectangle {
                            required property int index
                            readonly property int val: barWin.cavaBars[index] || 0
                            width: Math.max(2, (parent.width - 30) / 16)
                            height: Math.max(2, (val / 100) * 20)
                            anchors.bottom: parent.bottom
                            radius: 1.5
                            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.28)
                            Behavior on height { NumberAnimation { duration: 60 } }
                        }
                    }
                }

                // Hover tint
                Rectangle {
                    anchors.fill: parent; radius: 8
                    color: medM.containsMouse ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.08) : "transparent"
                    Behavior on color { ColorAnimation { duration: 140 } }
                }

                RowLayout {
                    id: mediaRow
                    anchors.fill: parent
                    anchors.leftMargin: 6; anchors.rightMargin: 8
                    spacing: 6

                    Rectangle {
                        implicitWidth: 18; implicitHeight: 18; radius: 5; clip: true
                        color: Theme.surfaceTranslucent
                        Image {
                            anchors.fill: parent
                            source: barWin.activeMedia && barWin.activeMedia.trackArtUrl ? barWin.activeMedia.trackArtUrl : ""
                            fillMode: Image.PreserveAspectCrop
                        }
                        Text {
                            visible: !barWin.activeMedia || !barWin.activeMedia.trackArtUrl
                            anchors.centerIn: parent; text: "󰎆"; font.family: Theme.fontFamily; font.pixelSize: 10; color: Theme.accent
                        }
                    }

                    Text {
                        Layout.maximumWidth: 144
                        elide: Text.ElideRight
                        text: barWin.activeMedia ? (barWin.activeMedia.trackTitle || "Music") : ""
                        font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.text
                    }
                }

                MouseArea { id: medM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleMedia() }
            }

            // AI Usage icon (between Media Viewer and System Monitor) — minimalist single glyph
            Rectangle {
                implicitWidth: 24; implicitHeight: 24; radius: 7
                color: aiM.containsMouse ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.08) : "transparent"
                Behavior on color { ColorAnimation { duration: 140 } }
                Text { anchors.centerIn: parent; text: "󰚩"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.accent }
                MouseArea { id: aiM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleAi() }
            }

            // Software Manager icon (right next to the AI button)
            Rectangle {
                implicitWidth: 24; implicitHeight: 24; radius: 7
                color: swM.containsMouse ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.08) : "transparent"
                Behavior on color { ColorAnimation { duration: 140 } }
                Text { anchors.centerIn: parent; text: "󰏖"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.accent }
                MouseArea { id: swM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleSoftware() }
            }

            // Compact RAM-Chip System Monitor Icon (Accent purple + crisp readable number inside!)
            Rectangle {
                implicitWidth: 28; implicitHeight: 24; radius: 7
                color: monM.containsMouse ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.08) : "transparent"
                Behavior on color { ColorAnimation { duration: 140 } }

                Item {
                    anchors.centerIn: parent
                    width: 22; height: 17

                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter; anchors.top: parent.top; spacing: 3
                        Repeater { model: 3; Rectangle { width: 1.5; height: 2; color: Theme.accent; opacity: 0.75 } }
                    }
                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter; anchors.bottom: parent.bottom; spacing: 3
                        Repeater { model: 3; Rectangle { width: 1.5; height: 2; color: Theme.accent; opacity: 0.75 } }
                    }

                    Rectangle {
                        anchors.centerIn: parent
                        width: 22; height: 13
                        radius: 3.5; clip: true
                        color: Theme.bg
                        border.width: 1.1
                        border.color: Theme.accent

                        Rectangle {
                            anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom
                            width: parent.width * Math.min(1, barWin.ramPct / 100)
                            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.32)
                            Behavior on width { NumberAnimation { duration: 300 } }
                        }

                        Text {
                            anchors.centerIn: parent
                            text: String(barWin.ramPct)
                            font.family: Theme.fontFamily; font.pixelSize: 8; font.bold: true
                            color: Theme.text
                        }
                    }
                }

                MouseArea { id: monM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleMonitor() }
            }

            // Home / Settings Gear Icon (Unified Accent Color!)
            Rectangle {
                implicitWidth: 24; implicitHeight: 24; radius: 7
                color: homeM.containsMouse ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.08) : "transparent"
                Behavior on color { ColorAnimation { duration: 140 } }
                Text { anchors.centerIn: parent; text: "󰒓"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.accent }
                MouseArea { id: homeM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleHome() }
            }
        }
    }
}
