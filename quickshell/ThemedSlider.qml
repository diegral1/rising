import QtQuick
import QtQuick.Controls

Slider {
    id: ts
    property color trackColor: Theme.accent
    implicitHeight: 22

    background: Rectangle {
        x: ts.leftPadding
        y: ts.topPadding + ts.availableHeight / 2 - height / 2
        implicitWidth: 160
        implicitHeight: 5
        width: ts.availableWidth
        height: implicitHeight
        radius: 3
        color: Theme.surfaceWell

        Rectangle {
            width: ts.visualPosition * parent.width
            height: parent.height
            radius: 3
            color: ts.trackColor
        }
    }

    handle: Rectangle {
        x: ts.leftPadding + ts.visualPosition * (ts.availableWidth - width)
        y: ts.topPadding + ts.availableHeight / 2 - height / 2
        implicitWidth: 14
        implicitHeight: 14
        radius: 7
        color: Theme.text
        border.width: 2
        border.color: ts.trackColor
        scale: ts.pressed ? 1.14 : (ts.hovered ? 1.06 : 1.0)

        Behavior on scale {
            NumberAnimation {
                duration: Theme.durationEffectsFast
                easing.type: Easing.Bezier
                easing.bezierCurve: Theme.curveSpatialFast
            }
        }
    }
}
