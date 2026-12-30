import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets

PanelWindow {
    id: trayWin

    property bool open: false
    property bool _shown: false
    property var trayItem: null
    property var menuStack: []
    property real anchorX: 140
    property real glideY: -6

    readonly property var currentHandle: menuStack.length > 0 ? menuStack[menuStack.length - 1].handle : null
    readonly property string currentTitle: menuStack.length > 0 ? menuStack[menuStack.length - 1].title : ""
    readonly property bool inSubmenu: menuStack.length > 1

    visible: _shown

    function openFor(item, xPos) {
        if (!item || !item.hasMenu || !item.menu) return;
        if (open && trayItem === item) {
            closeMenu();
            return;
        }
        closeTimer.stop();
        trayItem = item;
        anchorX = xPos;
        const label = (item.tooltipTitle && item.tooltipTitle.length > 0)
            ? item.tooltipTitle
            : ((item.title && item.title.length > 0) ? item.title : (item.id || ""));
        menuStack = [{ handle: item.menu, title: label }];
        _shown = true;
        glideY = -6;
        open = true;
        glideY = 0;
    }

    function pushSubmenu(entry) {
        if (!entry || !entry.hasChildren) return;
        const next = menuStack.slice();
        next.push({ handle: entry, title: entry.text || "Submenu" });
        menuStack = next;
    }

    function popSubmenu() {
        if (menuStack.length <= 1) {
            closeMenu();
            return;
        }
        const next = menuStack.slice(0, menuStack.length - 1);
        menuStack = next;
    }

    function closeMenu() {
        if (!open && !_shown) return;
        open = false;
        glideY = -6;
        closeTimer.restart();
    }

    onOpenChanged: {
        if (!open) {
            glideY = -6;
            closeTimer.restart();
        } else {
            closeTimer.stop();
            _shown = true;
            glideY = 0;
        }
    }

    Timer {
        id: closeTimer
        interval: Theme.durationEffects + 30
        onTriggered: {
            if (!trayWin.open) {
                trayWin._shown = false;
                trayWin.menuStack = [];
                trayWin.trayItem = null;
            }
        }
    }

    Behavior on glideY {
        NumberAnimation {
            duration: trayWin.open ? Theme.durationSpatialFast : Theme.durationEffectsFast
            easing.type: Easing.Bezier
            easing.bezierCurve: trayWin.open ? Theme.curveSpatialFast : Theme.curveEffects
        }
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

    QsMenuOpener {
        id: menuOpener
        menu: trayWin.currentHandle
    }

    // Clip Niri 3-pass GPU blur strictly to the floating Liquid Glass menu card
    BackgroundEffect.blurRegion: Region {
        item: blurProxy
        radius: 14
    }

    Item {
        id: blurProxy
        readonly property bool active: trayWin._shown && card.opacity >= 0.05 && card.height >= 16
        x: active ? Math.max(0, Math.round(card.x)) : 0
        y: active ? Math.max(0, Math.round(card.y)) : 0
        width: active ? Math.max(1, Math.min(Math.round(card.width), trayWin.width - x)) : 1
        height: active ? Math.max(1, Math.min(Math.round(card.height), trayWin.height - y)) : 1
    }

    // Click anywhere outside the menu to dismiss
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        onPressed: trayWin.closeMenu()
    }

    Item {
        focus: trayWin.open
        Keys.onEscapePressed: trayWin.popSubmenu()
    }

    Item {
        id: card
        readonly property int targetWidth: Math.min(300, Math.max(210, Math.ceil(menuCol.implicitWidth) + 16))
        readonly property int targetHeight: Math.min(460, Math.max(44, Math.ceil(menuCol.implicitHeight) + 16))

        width: targetWidth
        height: targetHeight
        x: Math.max(10, Math.min(trayWin.width - width - 10, Math.round(trayWin.anchorX - 18)))
        y: 38 + trayWin.glideY

        opacity: trayWin.open ? 1.0 : 0.0
        scale: trayWin.open ? 1.0 : 0.96
        transformOrigin: Item.TopLeft

        Behavior on opacity {
            NumberAnimation {
                duration: trayWin.open ? Theme.durationEffects : Theme.durationEffectsFast
                easing.type: Easing.Bezier
                easing.bezierCurve: Theme.curveEffects
            }
        }
        Behavior on scale {
            NumberAnimation {
                duration: trayWin.open ? Theme.durationSpatialFast : Theme.durationEffectsFast
                easing.type: Easing.Bezier
                easing.bezierCurve: trayWin.open ? Theme.curveSpatialFast : Theme.curveEffects
            }
        }

        // Subtle outer rim & ambient shadow
        Rectangle {
            x: -3; y: -1; width: parent.width + 6; height: parent.height + 5
            radius: 17; color: "transparent"; border.width: 3; border.color: Qt.rgba(0, 0, 0, 0.08); antialiasing: true
        }
        Rectangle {
            x: -1; y: -1; width: parent.width + 2; height: parent.height + 2
            radius: 15; color: "transparent"; border.width: 1; border.color: Qt.rgba(0, 0, 0, 0.30); antialiasing: true
        }

        GlassFrame {
            anchors.fill: parent
            radius: 14
            fillColor: Theme.bgTranslucent
            borderColor: Theme.borderTranslucent
        }

        // Absorb clicks inside the card so they don't fall through to the dismiss catcher
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        }

        Flickable {
            anchors.fill: parent
            anchors.margins: 8
            clip: true
            contentWidth: width
            contentHeight: menuCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds

            ColumnLayout {
                id: menuCol
                width: parent.width
                spacing: 2

                // Root app header or submenu Back bar
                Rectangle {
                    visible: trayWin.inSubmenu || trayWin.currentTitle !== ""
                    Layout.fillWidth: true
                    implicitHeight: trayWin.inSubmenu ? 28 : 22
                    radius: 8
                    color: (trayWin.inSubmenu && backM.containsMouse) ? Theme.surfaceHover : "transparent"

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 6

                        Text {
                            visible: trayWin.inSubmenu
                            text: "󰅁"
                            font.family: Theme.fontFamily
                            font.pixelSize: 13
                            color: Theme.text
                        }

                        Text {
                            Layout.fillWidth: true
                            text: trayWin.currentTitle
                            elide: Text.ElideRight
                            font.family: Theme.fontFamily
                            font.pixelSize: trayWin.inSubmenu ? 11 : 10
                            font.bold: true
                            color: trayWin.inSubmenu ? Theme.text : Theme.textMuted
                        }
                    }

                    MouseArea {
                        id: backM
                        anchors.fill: parent
                        enabled: trayWin.inSubmenu
                        hoverEnabled: true
                        cursorShape: trayWin.inSubmenu ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: trayWin.popSubmenu()
                    }
                }

                Rectangle {
                    visible: trayWin.inSubmenu || trayWin.currentTitle !== ""
                    Layout.fillWidth: true
                    Layout.topMargin: 2
                    Layout.bottomMargin: 3
                    Layout.leftMargin: 6
                    Layout.rightMargin: 6
                    implicitHeight: 1
                    color: Theme.dividerSubtle
                }

                Repeater {
                    id: entryRepeater
                    model: menuOpener.children

                    delegate: Item {
                        id: entryDelegate
                        required property var modelData
                        readonly property bool isSep: modelData && modelData.isSeparator
                        readonly property bool isEnabled: modelData && modelData.enabled
                        readonly property bool isSubmenu: modelData && modelData.hasChildren
                        readonly property bool isCheck: modelData && modelData.buttonType === QsMenuButtonType.CheckBox
                        readonly property bool isRadio: modelData && modelData.buttonType === QsMenuButtonType.RadioButton
                        readonly property bool isChecked: modelData && modelData.checkState === Qt.Checked
                        readonly property bool hasIcon: !isCheck && !isRadio && modelData && modelData.icon && String(modelData.icon).length > 0

                        Layout.fillWidth: true
                        implicitHeight: isSep ? 9 : 30
                        implicitWidth: isSep ? 120 : (rowLayout.implicitWidth + 18)

                        // Separator
                        Rectangle {
                            visible: entryDelegate.isSep
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: 6
                            anchors.rightMargin: 6
                            height: 1
                            color: Theme.dividerSubtle
                        }

                        // Action / submenu row
                        Rectangle {
                            visible: !entryDelegate.isSep
                            anchors.fill: parent
                            radius: 8
                            color: (entryDelegate.isEnabled && itemM.pressed)
                                ? Theme.surfacePressed
                                : ((entryDelegate.isEnabled && itemM.containsMouse) ? Theme.surfaceHover : "transparent")
                            opacity: entryDelegate.isEnabled ? 1.0 : 0.45

                            Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }

                            RowLayout {
                                id: rowLayout
                                anchors.fill: parent
                                anchors.leftMargin: 9
                                anchors.rightMargin: 9
                                spacing: 8

                                // Checkbox indicator
                                Rectangle {
                                    visible: entryDelegate.isCheck
                                    implicitWidth: 14
                                    implicitHeight: 14
                                    radius: 4
                                    color: entryDelegate.isChecked ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.25) : "transparent"
                                    border.width: 1
                                    border.color: entryDelegate.isChecked ? Theme.accent : Theme.borderTranslucent

                                    Text {
                                        visible: entryDelegate.isChecked
                                        anchors.centerIn: parent
                                        text: "󰄬"
                                        font.family: Theme.fontFamily
                                        font.pixelSize: 10
                                        color: Theme.text
                                    }
                                }

                                // Radio indicator
                                Rectangle {
                                    visible: entryDelegate.isRadio
                                    implicitWidth: 14
                                    implicitHeight: 14
                                    radius: 7
                                    color: "transparent"
                                    border.width: 1
                                    border.color: entryDelegate.isChecked ? Theme.accent : Theme.borderTranslucent

                                    Rectangle {
                                        visible: entryDelegate.isChecked
                                        anchors.centerIn: parent
                                        width: 6
                                        height: 6
                                        radius: 3
                                        color: Theme.accent
                                    }
                                }

                                // Optional item icon
                                IconImage {
                                    visible: entryDelegate.hasIcon
                                    implicitSize: 14
                                    source: entryDelegate.hasIcon ? entryDelegate.modelData.icon : ""
                                }

                                // Label
                                Text {
                                    Layout.fillWidth: true
                                    text: entryDelegate.modelData ? (entryDelegate.modelData.text || "") : ""
                                    elide: Text.ElideRight
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 12
                                    color: entryDelegate.isEnabled ? Theme.text : Theme.textMuted
                                }

                                // Submenu arrow
                                Text {
                                    visible: entryDelegate.isSubmenu
                                    text: "󰅂"
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 13
                                    color: Theme.textMuted
                                }
                            }

                            MouseArea {
                                id: itemM
                                anchors.fill: parent
                                enabled: entryDelegate.isEnabled
                                hoverEnabled: true
                                cursorShape: entryDelegate.isEnabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                onClicked: {
                                    if (!entryDelegate.modelData || !entryDelegate.isEnabled) return;
                                    if (entryDelegate.isSubmenu) {
                                        trayWin.pushSubmenu(entryDelegate.modelData);
                                    } else {
                                        entryDelegate.modelData.triggered();
                                        trayWin.closeMenu();
                                    }
                                }
                            }
                        }
                    }
                }

                // Fallback while DBusMenu populates
                Text {
                    visible: entryRepeater.count === 0
                    Layout.fillWidth: true
                    Layout.margins: 8
                    text: "Loading menu..."
                    horizontalAlignment: Text.AlignHCenter
                    font.family: Theme.fontFamily
                    font.pixelSize: 11
                    color: Theme.textMuted
                }
            }
        }
    }
}
