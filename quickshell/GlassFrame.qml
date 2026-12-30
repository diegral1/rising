import QtQuick

// Reusable Ardia 2 Liquid Glass surface chrome (100% GPU scene-graph, 144fps):
//   - Balanced dark translucent fill over Niri 3-pass GPU blur
//   - Subtle top-to-bottom specular sheen
//   - Crisp 1px specular border + top catchlight + subtle bottom refraction
//   - Micro inner dark bevel for glass thickness
Item {
    id: frame

    property real radius: Theme.panelRadius
    property color fillColor: Theme.bgTranslucent
    property color borderColor: Theme.borderTranslucent
    property real sheenOpacity: 1.0
    property bool showInnerBevel: true

    // Translucent glass body + 1px specular rim
    Rectangle {
        anchors.fill: parent
        radius: frame.radius
        color: frame.fillColor
        border.width: 1
        border.color: frame.borderColor
        antialiasing: true
    }

    // Subtle micro-bevel just inside the outer specular rim for Liquid Glass depth
    Rectangle {
        visible: frame.showInnerBevel && parent.width > 6 && parent.height > 6
        anchors.fill: parent
        anchors.margins: 1
        radius: Math.max(0, frame.radius - 1)
        color: "transparent"
        border.width: 1
        border.color: Qt.rgba(0, 0, 0, 0.24)
        antialiasing: true
    }

    // Soft top-down Liquid Glass sheen (matching Ardia SURFACE_GLASS_SHEEN_DARK)
    Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        radius: Math.max(0, frame.radius - 1)
        opacity: frame.sheenOpacity
        antialiasing: true
        gradient: Gradient {
            GradientStop { position: 0.0; color: Theme.glassSheenTop }
            GradientStop { position: 0.26; color: Qt.rgba(1, 1, 1, 0.014) }
            GradientStop { position: 0.68; color: "transparent" }
        }
    }

    // Crisp 1px specular top catchlight (brighter highlight along top glass edge)
    Rectangle {
        visible: parent.width > frame.radius * 1.6 && parent.height > 8
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: Math.min(parent.width * 0.25, Math.max(8, frame.radius * 0.72))
        anchors.rightMargin: Math.min(parent.width * 0.25, Math.max(8, frame.radius * 0.72))
        height: 1
        opacity: frame.sheenOpacity
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 0.16; color: Theme.glassRimTop }
            GradientStop { position: 0.84; color: Theme.glassRimTop }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }

    // Subtle bottom edge refraction rim
    Rectangle {
        visible: parent.width > frame.radius * 1.6 && parent.height > 12
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: Math.min(parent.width * 0.25, Math.max(10, frame.radius * 0.85))
        anchors.rightMargin: Math.min(parent.width * 0.25, Math.max(10, frame.radius * 0.85))
        height: 1
        opacity: frame.sheenOpacity * 0.8
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 0.22; color: Theme.glassRimBottom }
            GradientStop { position: 0.78; color: Theme.glassRimBottom }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }
}
