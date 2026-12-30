import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: sessWin

    property bool open: false
    property bool _shown: false
    visible: _shown

    Timer { id: sessCloseT; interval: Theme.durationSpatial + 30; onTriggered: sessWin._shown = false }
    onOpenChanged: {
        if (open) { sessCloseT.stop(); _shown = true; }
        else sessCloseT.restart();
    }

    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell-glass"
    WlrLayershell.exclusionMode: ExclusionMode.Ignore
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    color: "transparent"

    // Clip Niri GPU blur strictly to the centered floating Liquid Glass card
    BackgroundEffect.blurRegion: Region {
        item: sessBlurProxy
        radius: 22
    }

    Item {
        id: sessBlurProxy
        x: sessCard.x
        y: sessCard.y
        width: sessWin.open ? sessCard.width : 1
        height: sessWin.open ? sessCard.height : 1
    }

    // Soft dim scrim over desktop
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.36)
        opacity: sessWin.open ? 1.0 : 0.0
        Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }
    }

    MouseArea {
        anchors.fill: parent
        onClicked: sessWin.open = false
    }

    Item {
        focus: sessWin.open
        Keys.onEscapePressed: sessWin.open = false
    }

    Item {
        id: sessCard
        anchors.centerIn: parent
        width: 486
        height: 154

        opacity: sessWin.open ? 1.0 : 0.0
        scale: sessWin.open ? 1.0 : 0.94
        Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }
        Behavior on scale { NumberAnimation { duration: Theme.durationSpatial; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }

        // Outside-only crisp glass outline + soft halo
        Rectangle {
            x: -3; y: -1; width: parent.width + 6; height: parent.height + 5
            radius: 25; color: "transparent"; border.width: 3; border.color: Qt.rgba(0, 0, 0, 0.08); antialiasing: true
        }
        Rectangle {
            x: -1; y: -1; width: parent.width + 2; height: parent.height + 2
            radius: 23; color: "transparent"; border.width: 1; border.color: Qt.rgba(0, 0, 0, 0.30); antialiasing: true
        }

        GlassFrame {
            anchors.fill: parent
            radius: 22
        }

        MouseArea { anchors.fill: parent }

        RowLayout {
            anchors.fill: parent
            anchors.margins: 16
            spacing: 10

            Repeater {
                model: [
                    { icon: "󰌾", label: "Lock", cmd: ["hyprlock"], danger: false },
                    { icon: "󰤄", label: "Suspend", cmd: ["systemctl", "suspend"], danger: false },
                    { icon: "󰍃", label: "Logout", cmd: ["niri", "msg", "action", "quit", "--skip-confirmation"], danger: false },
                    { icon: "󰜉", label: "Reboot", cmd: ["systemctl", "reboot"], danger: false },
                    { icon: "󰐥", label: "Poweroff", cmd: ["systemctl", "poweroff"], danger: true }
                ]
                delegate: Rectangle {
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    radius: 14
                    color: btnM.containsMouse ? (modelData.danger ? Theme.danger : Theme.accent) : Theme.surfaceTranslucent
                    border.width: 1
                    border.color: btnM.containsMouse ? "transparent" : Theme.dividerSubtle
                    scale: btnM.pressed ? 0.95 : (btnM.containsMouse ? 1.02 : 1.0)

                    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }
                    Behavior on scale { NumberAnimation { duration: Theme.durationEffectsFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatialFast } }

                    ColumnLayout {
                        anchors.centerIn: parent
                        spacing: 6

                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            text: modelData.icon
                            font.family: Theme.fontFamily
                            font.pixelSize: 24
                            color: btnM.containsMouse ? Theme.bg : (modelData.danger ? Theme.danger : Theme.text)
                        }

                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            text: modelData.label
                            font.family: Theme.fontFamily
                            font.pixelSize: 11
                            font.bold: true
                            color: btnM.containsMouse ? Theme.bg : Theme.textMuted
                        }
                    }

                    MouseArea {
                        id: btnM
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            sessWin.open = false;
                            Quickshell.execDetached(modelData.cmd);
                        }
                    }
                }
            }
        }
    }
}
