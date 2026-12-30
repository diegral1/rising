import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

PanelWindow {
    id: carWin

    property bool open: false
    property bool _shown: false
    property bool animating: false
    property var wallpapers: []
    property int selectedIndex: 0

    property string oldWallPath: ""
    property string newWallPath: ""
    property real splitProgress: 0.0
    property real backdropOpacity: 0.0

    onOpenChanged: {
        if (open) {
            closeT.stop();
            settleT.stop();
            animating = false;
            splitProgress = 0.0;
            oldWallPath = Theme.wallpaper;
            newWallPath = "";
            _shown = true;
            backdropOpacity = 1.0;
            scanProc.running = true;
            keyCatcher.forceActiveFocus();
            if (Theme.name === "black") {
                Quickshell.execDetached([Theme.themeCtl, "wake-blackout"]);
            }
        } else if (!animating) {
            backdropOpacity = 0.0;
            closeT.restart();
            if (newWallPath === "" && Theme.name === "black") {
                Quickshell.execDetached([Theme.themeCtl, "enter-blackout"]);
            }
        }
    }

    Behavior on backdropOpacity {
        NumberAnimation {
            duration: carWin.open ? Theme.durationEffects : 220
            easing.type: Easing.Bezier
            easing.bezierCurve: Theme.curveEffects
        }
    }

    NumberAnimation {
        id: splitAnim
        target: carWin
        property: "splitProgress"
        from: 0.0
        to: 1.0
        duration: 860
        easing.type: Easing.OutQuart
        onFinished: settleT.restart()
    }

    // Brief settle pause after diagonal split completes so awww + themes are 100% ready,
    // then fade backdrop out so all windows smoothly reappear with the new theme!
    Timer {
        id: settleT
        interval: 90
        onTriggered: {
            carWin.backdropOpacity = 0.0;
            closeT.restart();
        }
    }

    Timer {
        id: closeT
        interval: 230
        onTriggered: {
            carWin._shown = false;
            carWin.animating = false;
            carWin.open = false;
            carWin.splitProgress = 0.0;
        }
    }

    visible: _shown
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell-carousel"
    WlrLayershell.exclusionMode: ExclusionMode.Ignore
    WlrLayershell.keyboardFocus: (open && !animating) ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    color: "transparent"

    function pickWallpaper(idx) {
        if (animating || idx < 0 || idx >= wallpapers.length) return;
        const path = wallpapers[idx];
        if (path === Theme.wallpaper) {
            if (Theme.name === "black") {
                Quickshell.execDetached([Theme.themeCtl, "enter-blackout"]);
            }
            carWin.open = false;
            return;
        }
        carWin.newWallPath = path;
        carWin.animating = true;
        carWin.splitProgress = 0.0;
        // Apply underlying wallpaper + handcrafted theme + saved RGB profile right away
        Theme.setWallpaper(path);
        // Launch 144fps center-outward diagonal split animation!
        splitAnim.restart();
    }

    function shortName(path) {
        const base = path.split("/").pop();
        return base.replace(/\.[^.]+$/, "").replace(/[-_]+/g, " ").toUpperCase();
    }

    Process {
        id: scanProc
        command: ["bash", "-c",
            "find \"$HOME/Wallpapers\" -maxdepth 1 -type f " +
            "\\( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \\) " +
            "2>/dev/null | sort"
        ]
        property var _buf: []
        onRunningChanged: if (running) _buf = []
        stdout: SplitParser {
            onRead: line => {
                const s = line.trim();
                if (s !== "") scanProc._buf.push(s);
            }
        }
        onExited: {
            carWin.wallpapers = scanProc._buf.slice();
            let curIdx = 0;
            for (let i = 0; i < carWin.wallpapers.length; i++) {
                if (carWin.wallpapers[i] === Theme.wallpaper) { curIdx = i; break; }
            }
            carWin.selectedIndex = curIdx;
        }
    }

    // === LAYER 1: Pure full-screen current wallpaper (hides all windows cleanly while choosing!) ===
    Item {
        anchors.fill: parent
        opacity: carWin.backdropOpacity

        Rectangle {
            anchors.fill: parent
            color: Theme.bg
        }

        Image {
            anchors.fill: parent
            source: carWin.oldWallPath !== "" ? ("file://" + carWin.oldWallPath) : ""
            fillMode: Image.PreserveAspectCrop
            asynchronous: false
        }

        // === LAYER 2: Center-outward diagonal split expanding BOTH upward & downward! ===
        Item {
            id: diagCurtain
            visible: carWin.animating && carWin.newWallPath !== ""
            readonly property real diagLen: Math.sqrt(carWin.width * carWin.width + carWin.height * carWin.height) * 1.15
            anchors.centerIn: parent
            width: diagLen
            height: Math.max(2, diagLen * carWin.splitProgress)
            rotation: 28
            clip: true

            // Counter-rotated new wallpaper (100% upright & pixel-aligned!)
            Image {
                anchors.centerIn: parent
                width: carWin.width
                height: carWin.height
                rotation: -28
                source: carWin.newWallPath !== "" ? ("file://" + carWin.newWallPath) : ""
                fillMode: Image.PreserveAspectCrop
                asynchronous: false
            }

            // Crisp glowing diagonal accent edges expanding outward
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 3
                color: Theme.accent
                opacity: Math.max(0.0, 1.0 - carWin.splitProgress * 1.1)
            }
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 3
                color: Theme.accent
                opacity: Math.max(0.0, 1.0 - carWin.splitProgress * 1.1)
            }
        }

        // Click anywhere on the pure wallpaper to cancel/close
        MouseArea {
            anchors.fill: parent
            enabled: !carWin.animating
            onClicked: carWin.open = false
        }
    }

    // === LAYER 3: Compact diagonal wallpaper bars near the bottom edge ===
    Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: if (!carWin.animating) carWin.open = false
        Keys.onLeftPressed: if (!carWin.animating) carWin.selectedIndex = Math.max(0, carWin.selectedIndex - 1)
        Keys.onRightPressed: if (!carWin.animating) carWin.selectedIndex = Math.min(carWin.wallpapers.length - 1, carWin.selectedIndex + 1)
        Keys.onReturnPressed: carWin.pickWallpaper(carWin.selectedIndex)
        Keys.onEnterPressed: carWin.pickWallpaper(carWin.selectedIndex)

        WheelHandler {
            enabled: !carWin.animating
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: ev => {
                const d = (ev.angleDelta.x !== 0) ? ev.angleDelta.x : ev.angleDelta.y;
                if (d < -20) carWin.selectedIndex = Math.min(carWin.wallpapers.length - 1, carWin.selectedIndex + 1);
                else if (d > 20) carWin.selectedIndex = Math.max(0, carWin.selectedIndex - 1);
            }
        }

        Item {
            id: stripWrap
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 44
            width: Math.min(parent.width - 100, sliceRow.implicitWidth + 70)
            height: 245

            opacity: (carWin.open && !carWin.animating) ? 1.0 : 0.0
            transform: Translate {
                y: (carWin.open && !carWin.animating) ? 0 : 28
                Behavior on y { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }
            }
            Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }

            Row {
                id: sliceRow
                anchors.centerIn: parent
                spacing: 11

                Repeater {
                    model: carWin.wallpapers
                    delegate: Item {
                        id: cardSlot
                        required property string modelData
                        required property int index

                        readonly property bool active: index === carWin.selectedIndex
                        readonly property bool isCurrent: modelData === Theme.wallpaper

                        width: active ? 210 : 104
                        height: active ? 225 : 192
                        anchors.verticalCenter: parent.verticalCenter
                        z: active ? 10 : 1

                        Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                        Behavior on height { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                        Rectangle {
                            id: slantBox
                            anchors.fill: parent
                            radius: 12
                            clip: true
                            color: Theme.bg
                            border.width: cardSlot.active ? 2.2 : 1
                            border.color: cardSlot.active ? Theme.accent : Theme.borderTranslucent

                            transform: Matrix4x4 {
                                matrix: Qt.matrix4x4(
                                    1,  0.22, 0, -22,
                                    0,  1,    0, 0,
                                    0,  0,    1, 0,
                                    0,  0,    0, 1
                                )
                            }

                            Image {
                                anchors.centerIn: parent
                                width: parent.width + 86
                                height: parent.height + 16
                                source: "file://" + cardSlot.modelData
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                                sourceSize.width: 512
                                opacity: cardSlot.active ? 1.0 : 0.68
                                Behavior on opacity { NumberAnimation { duration: 130 } }

                                transform: Matrix4x4 {
                                    matrix: Qt.matrix4x4(
                                        1, -0.22, 0, 22,
                                        0, 1,     0, 0,
                                        0, 0,     1, 0,
                                        0, 0,     0, 1
                                    )
                                }
                            }

                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                height: 46
                                gradient: Gradient {
                                    GradientStop { position: 0.0; color: "transparent" }
                                    GradientStop { position: 1.0; color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.88) }
                                }
                            }

                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                anchors.bottom: parent.bottom
                                anchors.bottomMargin: 9
                                text: carWin.shortName(cardSlot.modelData) + (cardSlot.isCurrent ? " ●" : "")
                                font.family: Theme.fontFamily
                                font.pixelSize: cardSlot.active ? 11 : 9
                                font.bold: true
                                color: cardSlot.active ? Theme.accent : Theme.text
                                transform: Matrix4x4 {
                                    matrix: Qt.matrix4x4(
                                        1, -0.22, 0, 0,
                                        0, 1,     0, 0,
                                        0, 0,     1, 0,
                                        0, 0,     0, 1
                                    )
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                enabled: !carWin.animating
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: carWin.selectedIndex = cardSlot.index
                                onClicked: carWin.pickWallpaper(cardSlot.index)
                            }
                        }
                    }
                }
            }

            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: -24
                implicitWidth: hintTxt.implicitWidth + 22
                implicitHeight: 24
                radius: 12
                color: Theme.bgTranslucent
                border.width: 1
                border.color: Theme.borderTranslucent

                Text {
                    id: hintTxt
                    anchors.centerIn: parent
                    text: "← → Navigate  ·  Click / Enter Apply  ·  Esc Close"
                    font.family: Theme.fontFamily
                    font.pixelSize: 9
                    color: Theme.textMuted
                }
            }
        }
    }
}
