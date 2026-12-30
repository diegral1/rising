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
    signal openTrayMenu(var trayItem, real anchorX)

    // Active-panel indicators for Ardia-style glowing glass pills
    property bool calendarActive: false
    property bool batteryActive: false
    property bool monitorActive: false
    property bool homeActive: false
    property bool mediaActive: false
    property bool aiActive: false
    property bool softwareActive: false

    // Kept for backwards compatibility (unused in barless mode)
    property bool leftAttached: false
    property bool rightAttached: false

    property bool trayExpanded: false
    property int ramPct: 0
    property var cavaBars: [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
    readonly property color barInk: "#ffffff"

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
        top: 0
        left: 0
        right: 0
    }

    // Balanced barless top edge: 30px exclusiveZone (+ 6px niri gap = 36px window top),
    // interactive band sits at y=6..30 (center y=18px = exact midpoint between y=0 and y=36).
    implicitHeight: 36
    exclusiveZone: 30
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "quickshell-bar"
    color: "transparent"

    mask: Region {
        x: 0
        y: 0
        width: barWin.width
        height: 34
    }

    // Hover-only smooth 1.2x scale wrapper (no circle/pill background)
    component FloatingGlassPill: Item {
        property bool hovered: false
        property bool active: false
        property bool pressed: false

        scale: pressed ? 0.94 : (hovered ? 1.2 : 1.0)
        transformOrigin: Item.Center

        Behavior on scale {
            NumberAnimation {
                duration: Theme.durationSpatialFast
                easing.type: Easing.Bezier
                easing.bezierCurve: Theme.curveSpatialFast
            }
        }
    }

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
    // and scoped to that music player's own audio stream.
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

        // Interactive content band centered symmetrically between top edge (0) and Niri windows (36)
        Item {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: 6
            height: 24

            // === LEFT: Compact Battery · Workspace Dots · Active App · Collapsible Tray ===
            RowLayout {
                anchors.left: parent.left
                anchors.leftMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                spacing: 8

                // Compact Horizontal Battery Pill (Far Left)
                FloatingGlassPill {
                    implicitWidth: 36; implicitHeight: 22
                    hovered: batMouse.containsMouse
                    active: barWin.batteryActive
                    pressed: batMouse.pressed

                    RowLayout {
                        anchors.centerIn: parent
                        spacing: 1.5

                        Rectangle {
                            implicitWidth: 26; implicitHeight: 13
                            radius: 4; clip: true
                            color: Theme.surfaceWell
                            border.width: 1.1
                            border.color: barWin.batCharging ? Theme.success : (barWin.batPct <= 20 ? Theme.danger : barWin.barInk)

                            Rectangle {
                                anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom
                                anchors.margins: 1.2; radius: 2.2
                                width: Math.max(0, (parent.width - 2.4) * Math.min(1, barWin.batPct / 100))
                                color: barWin.batCharging ? Qt.rgba(Theme.success.r, Theme.success.g, Theme.success.b, 0.42) : (barWin.batPct <= 20 ? Qt.rgba(Theme.danger.r, Theme.danger.g, Theme.danger.b, 0.45) : Qt.rgba(1, 1, 1, 0.30))
                                Behavior on width { NumberAnimation { duration: 280; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatialFast } }
                            }

                            Text {
                                anchors.centerIn: parent
                                text: String(barWin.batPct)
                                font.family: Theme.fontFamily; font.pixelSize: 8; font.bold: true
                                color: barWin.barInk
                                style: Text.Raised; styleColor: Theme.textShadow
                            }
                        }

                        Rectangle {
                            implicitWidth: 2; implicitHeight: 5; radius: 1
                            color: barWin.batCharging ? Theme.success : (barWin.batPct <= 20 ? Theme.danger : barWin.barInk)
                        }
                    }

                    MouseArea { id: batMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleBattery() }
                }

                Rectangle { width: 1; height: 10; radius: 1; color: Qt.rgba(1, 1, 1, 0.22) }

                // Workspace Dots (floating directly on the edge, Ardia smooth morph)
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
                            color: active ? barWin.barInk : (wsM.containsMouse ? Qt.rgba(1, 1, 1, 0.80) : Qt.rgba(1, 1, 1, 0.38))
                            border.width: active ? 0 : 0.6
                            border.color: Qt.rgba(0, 0, 0, 0.25)
                            scale: wsM.containsMouse ? 1.2 : 1.0

                            Behavior on scale {
                                NumberAnimation {
                                    duration: Theme.durationSpatialFast
                                    easing.type: Easing.Bezier
                                    easing.bezierCurve: Theme.curveSpatialFast
                                }
                            }
                            Behavior on implicitWidth {
                                NumberAnimation {
                                    duration: Theme.durationSpatialFast
                                    easing.type: Easing.Bezier
                                    easing.bezierCurve: Theme.curveSpatial
                                }
                            }
                            Behavior on color {
                                ColorAnimation { duration: Theme.durationEffectsFast }
                            }
                            MouseArea {
                                id: wsM
                                anchors.fill: parent
                                anchors.margins: -5
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: NiriState.focusWorkspace(modelData.idx)
                            }
                        }
                    }
                }

                Rectangle { visible: barWin.activeIconSource !== ""; width: 1; height: 10; radius: 1; color: Qt.rgba(1, 1, 1, 0.22) }

                // Active App Icon
                Item {
                    visible: barWin.activeIconSource !== ""
                    implicitWidth: 20; implicitHeight: 20
                    opacity: visible ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: Theme.durationEffectsFast } }
                    IconImage { anchors.centerIn: parent; implicitSize: 16; source: barWin.activeIconSource }
                }

                // Collapsible System Tray
                RowLayout {
                    spacing: 4
                    FloatingGlassPill {
                        implicitWidth: 22; implicitHeight: 22
                        hovered: trayHover.containsMouse
                        active: barWin.trayExpanded
                        pressed: trayHover.pressed

                        Text {
                            anchors.centerIn: parent
                            text: barWin.trayExpanded ? "󰅁" : "󰅂"
                            font.family: Theme.fontFamily; font.pixelSize: 14
                            color: barWin.barInk
                            style: Text.Raised; styleColor: Theme.textShadow
                        }
                        MouseArea { id: trayHover; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: barWin.trayExpanded = !barWin.trayExpanded }
                    }

                    Item {
                        visible: opacity > 0.01 && SystemTray.items.values.length > 0
                        opacity: barWin.trayExpanded ? 1.0 : 0.0
                        implicitHeight: 24
                        implicitWidth: barWin.trayExpanded ? (trayRow.implicitWidth + 14) : 0
                        clip: true
                        Behavior on implicitWidth {
                            NumberAnimation {
                                duration: Theme.durationSpatialFast
                                easing.type: Easing.Bezier
                                easing.bezierCurve: Theme.curveSpatial
                            }
                        }
                        Behavior on opacity {
                            NumberAnimation {
                                duration: Theme.durationEffectsFast
                                easing.type: Easing.Bezier
                                easing.bezierCurve: Theme.curveEffects
                            }
                        }

                        // Soft floating glass capsule around expanded tray items
                        Rectangle {
                            anchors.fill: parent
                            radius: 12
                            color: Theme.pillHoverBg
                            border.width: 1
                            border.color: Theme.pillBorder
                        }

                        RowLayout {
                            id: trayRow
                            anchors.centerIn: parent; spacing: 8
                            Repeater {
                                model: SystemTray.items
                                delegate: Item {
                                    id: trayItem
                                    required property var modelData
                                    implicitWidth: 18; implicitHeight: 18
                                    scale: trayM.containsMouse ? 1.2 : 1.0
                                    Behavior on scale {
                                        NumberAnimation {
                                            duration: Theme.durationSpatialFast
                                            easing.type: Easing.Bezier
                                            easing.bezierCurve: Theme.curveSpatialFast
                                        }
                                    }
                                    IconImage { anchors.centerIn: parent; implicitSize: 15; source: modelData.icon }
                                    MouseArea {
                                        id: trayM
                                        anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton; cursorShape: Qt.PointingHandCursor
                                        onClicked: mouse => {
                                            const pt = trayItem.mapToItem(null, trayItem.width / 2, trayItem.height + 6);
                                            if (mouse.button === Qt.RightButton) {
                                                if (modelData.hasMenu) barWin.openTrayMenu(modelData, pt.x);
                                                else modelData.secondaryActivate();
                                            } else if (mouse.button === Qt.MiddleButton) {
                                                modelData.secondaryActivate();
                                            } else if (mouse.button === Qt.LeftButton) {
                                                if (modelData.onlyMenu && modelData.hasMenu) barWin.openTrayMenu(modelData, pt.x);
                                                else modelData.activate();
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // === CENTER: Floating Single-Line Clock — Date · Time ===
            FloatingGlassPill {
                anchors.centerIn: parent
                implicitHeight: 22
                implicitWidth: clkCol.implicitWidth + 16
                hovered: clkMouse.containsMouse
                active: barWin.calendarActive
                pressed: clkMouse.pressed

                RowLayout {
                    id: clkCol
                    anchors.centerIn: parent; spacing: 8
                    Text {
                        text: barWin.dateStr
                        font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true
                        color: barWin.barInk
                        style: Text.Raised; styleColor: Theme.textShadow
                    }
                    Text {
                        text: "·"
                        font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true
                        color: Qt.rgba(1, 1, 1, 0.55)
                    }
                    Text {
                        text: barWin.timeStr
                        font.family: Theme.fontFamily; font.pixelSize: 13; font.bold: true
                        color: barWin.barInk
                        style: Text.Raised; styleColor: Theme.textShadow
                    }
                }
                MouseArea { id: clkMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleCalendar() }
            }

            // === RIGHT: [Media Action] · [Music + Cava] · [AI] · [Software] · [RAM] · [Home] ===
            RowLayout {
                anchors.right: parent.right
                anchors.rightMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6

                // Mini Media Action Feedback Icon (Play/Pause/Next/Prev)
                Item {
                    visible: opacity > 0.01
                    opacity: barWin.mediaActionVisible ? 1.0 : 0.0
                    implicitWidth: barWin.mediaActionVisible ? 22 : 0
                    implicitHeight: 22
                    clip: true

                    Behavior on implicitWidth {
                        NumberAnimation {
                            duration: Theme.durationSpatialFast
                            easing.type: Easing.Bezier
                            easing.bezierCurve: Theme.curveSpatial
                        }
                    }
                    Behavior on opacity {
                        NumberAnimation {
                            duration: Theme.durationEffectsFast
                            easing.type: Easing.Bezier
                            easing.bezierCurve: Theme.curveEffects
                        }
                    }

                    Rectangle {
                        anchors.centerIn: parent
                        width: 22; height: 22; radius: 11
                        color: Qt.rgba(1, 1, 1, 0.16)
                        border.width: 1
                        border.color: Qt.rgba(1, 1, 1, 0.45)
                        scale: barWin.mediaActionVisible ? 1.0 : 0.78
                        Behavior on scale {
                            NumberAnimation {
                                duration: Theme.durationSpatialFast
                                easing.type: Easing.Bezier
                                easing.bezierCurve: Theme.curveSpatial
                            }
                        }

                        Text {
                            anchors.centerIn: parent
                            text: barWin.mediaActionIcon
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            color: barWin.barInk
                            style: Text.Raised; styleColor: Theme.textShadow
                        }
                    }
                }

                // Music-Only Floating Media Viewer with Cava Visualizer BEHIND thumbnail & title
                Item {
                    visible: barWin.activeMedia !== null
                    implicitHeight: 22
                    implicitWidth: Math.min(190, mediaRow.implicitWidth + 14)
                    scale: medM.pressed ? 0.94 : (medM.containsMouse ? 1.2 : 1.0)
                    transformOrigin: Item.Center

                    Behavior on scale {
                        NumberAnimation {
                            duration: Theme.durationSpatialFast
                            easing.type: Easing.Bezier
                            easing.bezierCurve: Theme.curveSpatialFast
                        }
                    }

                    // Subtle Cava Audio Visualizer bars seamlessly BEHIND thumbnail & title
                    Row {
                        visible: barWin.musicPlaying
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        anchors.bottomMargin: 2
                        height: 18
                        spacing: 2

                        Repeater {
                            model: 16
                            delegate: Rectangle {
                                required property int index
                                readonly property int val: barWin.cavaBars[index] || 0
                                width: Math.max(2, (parent.width - 30) / 16)
                                height: Math.max(2, (val / 100) * 16)
                                anchors.bottom: parent.bottom
                                radius: 1.5
                                color: Qt.rgba(1, 1, 1, 0.30)
                                Behavior on height { NumberAnimation { duration: 60 } }
                            }
                        }
                    }

                    RowLayout {
                        id: mediaRow
                        anchors.fill: parent
                        anchors.leftMargin: 6; anchors.rightMargin: 8
                        spacing: 6

                        Rectangle {
                            implicitWidth: 18; implicitHeight: 18; radius: 6; clip: true
                            color: Theme.surfaceWell
                            border.width: 0.8
                            border.color: Theme.pillBorder
                            Image {
                                anchors.fill: parent
                                source: barWin.activeMedia && barWin.activeMedia.trackArtUrl ? barWin.activeMedia.trackArtUrl : ""
                                fillMode: Image.PreserveAspectCrop
                            }
                            Text {
                                visible: !barWin.activeMedia || !barWin.activeMedia.trackArtUrl
                                anchors.centerIn: parent; text: "󰎆"; font.family: Theme.fontFamily; font.pixelSize: 10; color: barWin.barInk
                            }
                        }

                        Text {
                            Layout.maximumWidth: 144
                            elide: Text.ElideRight
                            text: barWin.activeMedia ? (barWin.activeMedia.trackTitle || "Music") : ""
                            font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: barWin.barInk
                            style: Text.Raised; styleColor: Theme.textShadow
                        }
                    }

                    MouseArea { id: medM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleMedia() }
                }

                // AI Usage icon
                FloatingGlassPill {
                    implicitWidth: 24; implicitHeight: 22
                    hovered: aiM.containsMouse
                    active: barWin.aiActive
                    pressed: aiM.pressed
                    Text {
                        anchors.centerIn: parent; text: "󰚩"
                        font.family: Theme.fontFamily; font.pixelSize: 15; color: barWin.barInk
                        style: Text.Raised; styleColor: Theme.textShadow
                    }
                    MouseArea { id: aiM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleAi() }
                }

                // Software Manager icon
                FloatingGlassPill {
                    implicitWidth: 24; implicitHeight: 22
                    hovered: swM.containsMouse
                    active: barWin.softwareActive
                    pressed: swM.pressed
                    Text {
                        anchors.centerIn: parent; text: "󰏖"
                        font.family: Theme.fontFamily; font.pixelSize: 14; color: barWin.barInk
                        style: Text.Raised; styleColor: Theme.textShadow
                    }
                    MouseArea { id: swM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleSoftware() }
                }

                // Compact RAM-Chip System Monitor Icon
                FloatingGlassPill {
                    implicitWidth: 28; implicitHeight: 22
                    hovered: monM.containsMouse
                    active: barWin.monitorActive
                    pressed: monM.pressed

                    Item {
                        anchors.centerIn: parent
                        width: 22; height: 17

                        Row {
                            anchors.horizontalCenter: parent.horizontalCenter; anchors.top: parent.top; spacing: 3
                            Repeater { model: 3; Rectangle { width: 1.5; height: 2; color: barWin.barInk; opacity: 0.85 } }
                        }
                        Row {
                            anchors.horizontalCenter: parent.horizontalCenter; anchors.bottom: parent.bottom; spacing: 3
                            Repeater { model: 3; Rectangle { width: 1.5; height: 2; color: barWin.barInk; opacity: 0.85 } }
                        }

                        Rectangle {
                            anchors.centerIn: parent
                            width: 22; height: 13
                            radius: 3.5; clip: true
                            color: Theme.surfaceWell
                            border.width: 1.1
                            border.color: barWin.barInk

                            Rectangle {
                                anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom
                                width: parent.width * Math.min(1, barWin.ramPct / 100)
                                color: Qt.rgba(1, 1, 1, 0.30)
                                Behavior on width { NumberAnimation { duration: 280; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatialFast } }
                            }

                            Text {
                                anchors.centerIn: parent
                                text: String(barWin.ramPct)
                                font.family: Theme.fontFamily; font.pixelSize: 8; font.bold: true
                                color: barWin.barInk
                                style: Text.Raised; styleColor: Theme.textShadow
                            }
                        }
                    }

                    MouseArea { id: monM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleMonitor() }
                }

                // Home / Settings Gear Icon
                FloatingGlassPill {
                    implicitWidth: 24; implicitHeight: 22
                    hovered: homeM.containsMouse
                    active: barWin.homeActive
                    pressed: homeM.pressed
                    Text {
                        anchors.centerIn: parent; text: "󰒓"
                        font.family: Theme.fontFamily; font.pixelSize: 14; color: barWin.barInk
                        style: Text.Raised; styleColor: Theme.textShadow
                    }
                    MouseArea { id: homeM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPressed: barWin.toggleHome() }
                }
            }
        }
    }
}
