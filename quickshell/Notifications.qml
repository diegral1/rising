import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Services.Notifications
import Quickshell.Widgets

Scope {
    id: notifScope

    property var activeNotifs: []

    function resolveIcon(notif) {
        if (!notif) return "";
        const ai = notif.appIcon || "";
        if (ai.startsWith("/")) return "file://" + ai;
        if (ai.startsWith("file://")) return ai;
        if (ai !== "") {
            const p = Quickshell.iconPath(ai, true);
            if (p !== "") return p;
        }
        const de = notif.desktopEntry || notif.appName || "";
        if (de !== "") {
            if (de.toLowerCase().indexOf("draw") !== -1) return "file:///home/diegral/Projects/tldraw-studio/icon.svg";
            const entry = DesktopEntries.heuristicLookup(de);
            if (entry && entry.icon) {
                if (entry.icon.startsWith("/")) return "file://" + entry.icon;
                return Quickshell.iconPath(entry.icon, true);
            }
            return Quickshell.iconPath(de.toLowerCase(), true);
        }
        return "";
    }

    function focusSourceApp(notif) {
        if (!notif) return;
        const app = (notif.desktopEntry || notif.appName || "").trim();
        if (app === "") return;
        Quickshell.execDetached(["bash", "-c",
            "q=\"$(echo \"$1\" | tr '[:upper:]' '[:lower:]')\"; " +
            "wid=$(niri msg --json windows 2>/dev/null | jq -r --arg q \"$q\" " +
            "'first(.[] | select(((.app_id // \"\") | ascii_downcase | contains($q)) or ((.title // \"\") | ascii_downcase | contains($q))) | .id) // empty'); " +
            "if [ -n \"$wid\" ]; then niri msg action focus-window --id \"$wid\" >/dev/null 2>&1; fi",
            "_", app
        ]);
    }

    NotificationServer {
        id: server
        bodySupported: true
        actionsSupported: true
        imageSupported: true
        onNotification: notif => {
            notif.tracked = true;
            const list = notifScope.activeNotifs.slice();
            list.unshift(notif);
            if (list.length > 5) list.pop();
            notifScope.activeNotifs = list;

            const ms = (notif.actions && notif.actions.length > 0) ? 7500 : 4800;
            const timer = Qt.createQmlObject('import QtQuick; Timer { interval: ' + ms + '; repeat: false }', notifScope);
            timer.triggered.connect(() => {
                notifScope.removeNotif(notif);
                timer.destroy();
            });
            timer.start();
        }
    }

    function removeNotif(notif) {
        const idx = activeNotifs.indexOf(notif);
        if (idx !== -1) {
            const list = activeNotifs.slice();
            list.splice(idx, 1);
            activeNotifs = list;
        }
    }

    PanelWindow {
        id: notifWin
        visible: notifScope.activeNotifs.length > 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell-notif"
        WlrLayershell.exclusionMode: ExclusionMode.Ignore

        anchors {
            top: true
            right: true
        }

        margins {
            top: 46
            right: 12
        }

        implicitWidth: 348
        implicitHeight: col.implicitHeight + 20
        color: "transparent"

        GlassFrame {
            anchors.fill: parent
            radius: Theme.panelRadius
        }

        ColumnLayout {
            id: col
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 10
            spacing: 7

            Repeater {
                model: notifScope.activeNotifs
                delegate: Rectangle {
                    id: card
                    required property var modelData
                    readonly property string iconSrc: notifScope.resolveIcon(modelData)

                    Layout.fillWidth: true
                    implicitHeight: innerCol.implicitHeight + 16
                    radius: 13
                    color: cardHover.containsMouse ? Theme.surfaceElevated : Theme.surfaceTranslucent
                    border.width: 1
                    border.color: cardHover.containsMouse ? Theme.borderTranslucent : Theme.dividerSubtle
                    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }

                    opacity: 0
                    transform: Translate {
                        id: cardSlide
                        x: 16
                        Behavior on x { NumberAnimation { duration: Theme.durationSpatialFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
                    }
                    Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }
                    Component.onCompleted: { card.opacity = 1; cardSlide.x = 0; }

                    MouseArea {
                        id: cardHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            notifScope.focusSourceApp(card.modelData);
                            notifScope.removeNotif(card.modelData);
                        }
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        anchors.margins: 7
                        width: 3
                        radius: 2
                        color: Theme.accent
                    }

                    ColumnLayout {
                        id: innerCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.leftMargin: 16
                        anchors.rightMargin: 10
                        anchors.topMargin: 8
                        spacing: 5

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 7

                            Item {
                                visible: card.iconSrc !== ""
                                implicitWidth: 18
                                implicitHeight: 18
                                IconImage {
                                    anchors.centerIn: parent
                                    implicitSize: 17
                                    source: card.iconSrc
                                }
                            }

                            Text {
                                text: card.modelData.appName || "Notification"
                                font.family: Theme.fontFamily
                                font.pixelSize: 10
                                font.bold: true
                                color: Theme.accent
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }

                            Text {
                                text: "✕"
                                font.family: Theme.fontFamily
                                font.pixelSize: 11
                                color: Theme.textMuted
                                MouseArea {
                                    anchors.fill: parent
                                    anchors.margins: -5
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        card.modelData.dismiss();
                                        notifScope.removeNotif(card.modelData);
                                    }
                                }
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: card.modelData.summary || ""
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            font.bold: true
                            color: Theme.text
                            wrapMode: Text.WordWrap
                        }

                        Text {
                            visible: (card.modelData.body || "") !== ""
                            Layout.fillWidth: true
                            text: card.modelData.body || ""
                            font.family: Theme.fontFamily
                            font.pixelSize: 11
                            color: Theme.textMuted
                            wrapMode: Text.WordWrap
                            maximumLineCount: 3
                            elide: Text.ElideRight
                        }

                        Flow {
                            visible: card.modelData.actions && card.modelData.actions.length > 0
                            Layout.fillWidth: true
                            Layout.topMargin: 2
                            spacing: 6

                            Repeater {
                                model: card.modelData.actions || []
                                delegate: Rectangle {
                                    required property var modelData
                                    implicitWidth: actTxt.implicitWidth + 18
                                    implicitHeight: 24
                                    radius: 8
                                    color: actM.containsMouse ? Theme.accent : Theme.surfaceWell
                                    border.width: 1
                                    border.color: Theme.borderTranslucent
                                    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }

                                    Text {
                                        id: actTxt
                                        anchors.centerIn: parent
                                        text: modelData.text || "Open"
                                        font.family: Theme.fontFamily
                                        font.pixelSize: 10
                                        font.bold: true
                                        color: actM.containsMouse ? Theme.bg : Theme.text
                                    }

                                    MouseArea {
                                        id: actM
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            modelData.invoke();
                                            notifScope.removeNotif(card.modelData);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
