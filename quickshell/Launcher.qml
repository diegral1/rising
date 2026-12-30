import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets

PanelWindow {
    id: launcherWin

    property bool open: false
    property bool _shown: false
    visible: _shown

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

    property string query: ""
    property int selectedIndex: 0

    Timer { id: lCloseT; interval: Theme.durationSpatial + 30; onTriggered: launcherWin._shown = false }

    onOpenChanged: {
        if (open) {
            lCloseT.stop();
            _shown = true;
            query = "";
            selectedIndex = 0;
            searchInput.text = "";
            searchInput.forceActiveFocus();
        } else {
            lCloseT.restart();
        }
    }

    // Clip Niri GPU blur strictly to the centered floating Liquid Glass card
    BackgroundEffect.blurRegion: Region {
        item: launcherBlurProxy
        radius: Theme.panelRadius
    }

    Item {
        id: launcherBlurProxy
        x: launcherCard.x
        y: launcherCard.y
        width: launcherWin.open ? Math.max(1, launcherCard.width) : 1
        height: launcherWin.open ? Math.max(1, launcherCard.height) : 1
    }

    // Inline math calculator when query starts with '='
    readonly property string calcResult: {
        const q = query.trim();
        if (!q.startsWith("=")) return "";
        const expr = q.slice(1).trim();
        if (!expr || !/^[0-9+\-*/().,%\s^]+$/.test(expr)) return "";
        try {
            const val = Function('"use strict"; return (' + expr.replace(/\^/g, "**") + ')')();
            if (typeof val === "number" && isFinite(val)) return String(val);
        } catch (e) {}
        return "";
    }

    readonly property var filteredApps: {
        const q = query.trim().toLowerCase();
        if (q.startsWith("=")) return [];
        const all = DesktopEntries.applications.values;
        const out = [];
        for (let i = 0; i < all.length; i++) {
            const app = all[i];
            if (!app || app.noDisplay) continue;
            const name = (app.name || "").toLowerCase();
            const comment = (app.comment || "").toLowerCase();
            const generic = (app.genericName || "").toLowerCase();
            if (q === "" || name.indexOf(q) !== -1 || comment.indexOf(q) !== -1 || generic.indexOf(q) !== -1) {
                out.push(app);
            }
        }
        out.sort((a, b) => {
            if (q !== "") {
                const as = a.name.toLowerCase().startsWith(q) ? 0 : 1;
                const bs = b.name.toLowerCase().startsWith(q) ? 0 : 1;
                if (as !== bs) return as - bs;
            }
            return a.name.localeCompare(b.name);
        });
        return out.slice(0, 40);
    }

    function launchSelected() {
        if (calcResult !== "") {
            Quickshell.execDetached(["wl-copy", calcResult]);
            open = false;
            return;
        }
        if (filteredApps.length > 0) {
            const idx = Math.max(0, Math.min(selectedIndex, filteredApps.length - 1));
            filteredApps[idx].execute();
            open = false;
        }
    }

    // Subtle dim scrim + backdrop click to close
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.22)
        opacity: launcherWin.open ? 1.0 : 0.0
        Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }
    }

    MouseArea {
        anchors.fill: parent
        onClicked: launcherWin.open = false
    }

    Item {
        id: launcherCard
        anchors.centerIn: parent
        width: 552
        height: Math.min(480, 88 + (launcherWin.calcResult !== "" ? 58 : Math.min(launcherWin.filteredApps.length, 8) * 46))

        opacity: launcherWin.open ? 1.0 : 0.0
        transform: [
            Scale {
                origin.x: launcherCard.width / 2
                origin.y: launcherCard.height * 0.25
                xScale: launcherWin.open ? 1.0 : 0.94
                yScale: launcherWin.open ? 1.0 : 0.94
                Behavior on xScale { NumberAnimation { duration: Theme.durationSpatial; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
                Behavior on yScale { NumberAnimation { duration: Theme.durationSpatial; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
            },
            Translate {
                y: launcherWin.open ? 0 : -10
                Behavior on y { NumberAnimation { duration: Theme.durationSpatial; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
            }
        ]
        Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }
        Behavior on height { NumberAnimation { duration: Theme.durationSpatialFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }

        // Outside-only crisp glass outline + soft halo
        Rectangle {
            x: -3; y: -1; width: parent.width + 6; height: parent.height + 5
            radius: Theme.panelRadius + 3; color: "transparent"
            border.width: 3; border.color: Qt.rgba(0, 0, 0, 0.07); antialiasing: true
        }
        Rectangle {
            x: -1; y: -1; width: parent.width + 2; height: parent.height + 2
            radius: Theme.panelRadius + 1; color: "transparent"
            border.width: 1; border.color: Qt.rgba(0, 0, 0, 0.30); antialiasing: true
        }

        GlassFrame {
            anchors.fill: parent
            radius: Theme.panelRadius
        }

        MouseArea { anchors.fill: parent } // prevent backdrop close

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 14
            spacing: 10

            // Search box (clean neutral wash inside Liquid Glass)
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 44
                radius: 13
                color: Theme.surfaceTranslucent
                border.width: 1
                border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55)

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    spacing: 10

                    Text {
                        text: "󰍉"
                        font.family: Theme.fontFamily
                        font.pixelSize: 16
                        color: Theme.accent
                    }

                    TextInput {
                        id: searchInput
                        Layout.fillWidth: true
                        font.family: Theme.fontFamily
                        font.pixelSize: 14
                        color: Theme.text
                        selectionColor: Theme.accent
                        selectedTextColor: Theme.bg
                        clip: true

                        Text {
                            visible: searchInput.text === ""
                            text: "Search apps... (or =2+2 to calculate)"
                            font.family: Theme.fontFamily
                            font.pixelSize: 13
                            color: Theme.textMuted
                        }

                        onTextChanged: {
                            launcherWin.query = text;
                            launcherWin.selectedIndex = 0;
                        }

                        Keys.onEscapePressed: launcherWin.open = false
                        Keys.onReturnPressed: launcherWin.launchSelected()
                        Keys.onEnterPressed: launcherWin.launchSelected()
                        Keys.onDownPressed: {
                            if (launcherWin.selectedIndex < launcherWin.filteredApps.length - 1) {
                                launcherWin.selectedIndex++;
                                appList.positionViewAtIndex(launcherWin.selectedIndex, ListView.Contain);
                            }
                        }
                        Keys.onUpPressed: {
                            if (launcherWin.selectedIndex > 0) {
                                launcherWin.selectedIndex--;
                                appList.positionViewAtIndex(launcherWin.selectedIndex, ListView.Contain);
                            }
                        }
                    }
                }
            }

            // Calculator result card
            Rectangle {
                visible: launcherWin.calcResult !== ""
                Layout.fillWidth: true
                implicitHeight: 48
                radius: 12
                color: Theme.surfaceElevated
                border.width: 1; border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55)

                RowLayout {
                    anchors.fill: parent; anchors.margins: 12; spacing: 10
                    Text { text: "󰪚"; font.family: Theme.fontFamily; font.pixelSize: 18; color: Theme.accent }
                    Text { text: launcherWin.calcResult; font.family: Theme.fontFamily; font.pixelSize: 16; font.bold: true; color: Theme.text; Layout.fillWidth: true }
                    Text { text: "Enter to copy"; font.family: Theme.fontFamily; font.pixelSize: 10; color: Theme.textMuted }
                }
            }

            // Apps list (clean neutral wash rows)
            ListView {
                id: appList
                visible: launcherWin.calcResult === ""
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 4
                model: launcherWin.filteredApps

                delegate: Rectangle {
                    required property var modelData
                    required property int index
                    readonly property bool selected: index === launcherWin.selectedIndex

                    width: ListView.view.width
                    implicitHeight: 42
                    radius: 11
                    color: selected ? Theme.surfaceElevated : (rowMouse.containsMouse ? Theme.surfaceTranslucent : "transparent")
                    border.width: selected ? 1 : 0
                    border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45)
                    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 12
                        spacing: 12

                        IconImage {
                            implicitSize: 24
                            source: Quickshell.iconPath(modelData.icon || "application-x-executable", true)
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                text: modelData.name
                                font.family: Theme.fontFamily
                                font.pixelSize: 13
                                font.bold: selected
                                color: selected ? Theme.accent : Theme.text
                            }

                            Text {
                                visible: (modelData.comment || "") !== ""
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                text: modelData.comment || ""
                                font.family: Theme.fontFamily
                                font.pixelSize: 10
                                color: Theme.textMuted
                            }
                        }
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: launcherWin.selectedIndex = index
                        onClicked: {
                            modelData.execute();
                            launcherWin.open = false;
                        }
                    }
                }
            }
        }
    }
}
