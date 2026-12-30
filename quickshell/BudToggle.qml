import QtQuick
import QtQuick.Layouts
import Quickshell

Rectangle {
    id: togRoot
    property string label: ""
    property bool on: false
    property string setKey: ""
    signal toggledOnOff(string key, bool nowOn)
    Layout.fillWidth: true; implicitHeight: 30; radius: 9
    color: togM.containsMouse ? Theme.surfaceElevated : Theme.surfaceWell
    border.width: 1; border.color: Theme.dividerSubtle
    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }
    RowLayout {
        anchors.fill: parent; anchors.leftMargin: 10; anchors.rightMargin: 8; spacing: 8
        Text { text: togRoot.label; font.family: Theme.fontFamily; font.pixelSize: 10; color: Theme.text; Layout.fillWidth: true }
        Rectangle {
            implicitWidth: 32; implicitHeight: 17; radius: 9
            color: togRoot.on ? Theme.accent : Theme.surfaceTranslucent
            border.width: 1; border.color: togRoot.on ? "transparent" : Theme.borderTranslucent
            Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }
            Rectangle {
                width: 13; height: 13; radius: 7; y: 2
                x: togRoot.on ? 17 : 2
                Behavior on x { NumberAnimation { duration: Theme.durationSpatialFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatialFast } }
                color: togRoot.on ? Theme.bg : Theme.textMuted
            }
        }
    }
    MouseArea {
        id: togM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
        onClicked: togRoot.toggledOnOff(togRoot.setKey, !togRoot.on)
    }
}
