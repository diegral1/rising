import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

PanelWindow {
    id: clipWin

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

    property var items: []
    property string filter: ""
    property real popupX: -1
    property real popupY: -1
    property bool positioned: false
    property int queueLeft: 0

    // Clip Niri GPU blur strictly to the cursor-anchored Liquid Glass card
    BackgroundEffect.blurRegion: Region {
        item: clipBlurProxy
        radius: 18
    }

    Item {
        id: clipBlurProxy
        x: clipWin.positioned ? Math.max(0, clipCard.x) : 0
        y: clipWin.positioned ? Math.max(0, clipCard.y) : 0
        width: (clipWin.positioned && clipWin.open) ? clipCard.width : 1
        height: (clipWin.positioned && clipWin.open) ? clipCard.height : 1
    }

    // True when a text preview looks like a key/token/password
    function looksSecret(s) {
        if (!s) return false;
        if (/-----BEGIN [A-Z ]*PRIVATE KEY-----/.test(s)) return true;
        if (/\b(?:sk-(?:proj-|ant-)?|ghp_|gho_|ghu_|ghs_|ghr_|github_pat_|xox[baprs]-|AIza[0-9A-Za-z_-]{10,})/.test(s)) return true;
        if (/\bAKIA[0-9A-Z]{16}\b/.test(s)) return true;
        if (/\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{5,}/.test(s)) return true;
        if (/\bBearer\s+[A-Za-z0-9._-]{10,}/.test(s)) return true;
        if (/(?:password|passwd|pwd|api[_-]?key|apikey|secret|access[_-]?key|token)\s*[:=]\s*\S{4,}/i.test(s)) return true;
        const toks = s.match(/[^\s]{40,}/g) || [];
        for (const t of toks) {
            if (/[0-9]/.test(t) && /[a-z]/.test(t) && /[A-Z]/.test(t) && t.indexOf("://") === -1) return true;
        }
        return false;
    }

    function maskToken(tok) {
        return tok.length > 4 ? tok.slice(0, 4) + "•".repeat(10) : tok;
    }

    function maskSecrets(s) {
        let out = s;
        out = out.replace(/(Bearer\s+)(\S{10,})/gi, (m, p1, p2) => p1 + clipWin.maskToken(p2));
        out = out.replace(/((?:password|passwd|pwd|api[_-]?key|apikey|secret|access[_-]?key|token)\s*[:=]\s*)(\S{4,})/gi, (m, p1, p2) => p1 + clipWin.maskToken(p2));
        out = out.replace(/\b(?:sk-(?:proj-|ant-)?|ghp_|gho_|ghu_|ghs_|ghr_|github_pat_|xox[baprs]-|AIza)[A-Za-z0-9_\-]{8,}\b/g, t => clipWin.maskToken(t));
        out = out.replace(/\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{5,}\b/g, t => clipWin.maskToken(t));
        out = out.replace(/\bAKIA[0-9A-Z]{16}\b/g, t => clipWin.maskToken(t));
        out = out.replace(/[^\s]{40,}/g, t => (t.indexOf("://") === -1 && /[0-9]/.test(t) && /[a-z]/.test(t) && /[A-Z]/.test(t)) ? clipWin.maskToken(t) : t);
        return out;
    }

    Process {
        id: queueProc
        command: ["clip-queue", "status"]
        stdout: SplitParser {
            onRead: line => {
                const p = line.trim().split(/\s+/);
                clipWin.queueLeft = parseInt(p[0]) || 0;
            }
        }
    }

    readonly property int cardW: 444
    readonly property int cardH: 472

    Timer { id: clipCloseT; interval: Theme.durationSpatial + 30; onTriggered: clipWin._shown = false }

    onOpenChanged: {
        if (open) {
            clipCloseT.stop();
            _shown = true;
            filter = "";
            positioned = false;
            clipSearch.text = "";
            clipSearch.forceActiveFocus();
            listProc.running = true;
            queueProc.running = true;
        } else {
            positioned = false;
            clipCloseT.restart();
        }
    }

    Process {
        id: listProc
        command: ["bash", "-c",
            "mkdir -p /tmp/cliphist-thumbs; " +
            "cliphist list | head -n 35 | while IFS= read -r line; do " +
            "  id=\"${line%%$'\t'*}\"; body=\"${line#*$'\t'}\"; " +
            "  if [[ \"$body\" == \"[[ binary data \"* ]]; then " +
            "    thumb=\"/tmp/cliphist-thumbs/${id}.img\"; " +
            "    [ -s \"$thumb\" ] || printf '%s\\n' \"$line\" | cliphist decode > \"$thumb\" 2>/dev/null; " +
            "    printf 'IMG|%s|%s|%s\\n' \"$id\" \"$thumb\" \"$body\"; " +
            "  else " +
            "    clean=\"${body//|/ }\"; " +
            "    printf 'TXT|%s||%s\\n' \"$id\" \"$clean\"; " +
            "  fi; " +
            "done"
        ]
        property var _buf: []
        onRunningChanged: if (running) _buf = []
        stdout: SplitParser {
            onRead: line => {
                const parts = line.split("|");
                if (parts.length >= 4) {
                    const kind = parts[0];
                    const id = parts[1];
                    const thumb = parts[2];
                    const preview = parts.slice(3).join("|");
                    listProc._buf.push({ isImage: kind === "IMG", id: id, thumb: thumb, preview: preview, secret: kind === "TXT" && clipWin.looksSecret(preview) });
                }
            }
        }
        onExited: clipWin.items = listProc._buf.slice()
    }

    readonly property var filteredItems: {
        const q = filter.trim().toLowerCase();
        if (q === "") return items;
        return items.filter(it => it.preview.toLowerCase().indexOf(q) !== -1);
    }

    function placeAtCursor(mx, my) {
        const margin = 14;
        const maxX = Math.max(margin, clipWin.width - cardW - margin);
        const maxY = Math.max(48, clipWin.height - cardH - margin);
        popupX = Math.max(margin, Math.min(mx - 20, maxX));
        popupY = Math.max(48, Math.min(my - 20, maxY));
        positioned = true;
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onEntered: if (!clipWin.positioned && clipWin.open) clipWin.placeAtCursor(mouseX, mouseY)
        onPositionChanged: m => { if (!clipWin.positioned && clipWin.open) clipWin.placeAtCursor(m.x, m.y); }
        onClicked: clipWin.open = false
    }

    Item {
        id: clipCard
        visible: clipWin.positioned
        opacity: (clipWin.positioned && clipWin.open) ? 1.0 : 0.0
        x: clipWin.popupX
        y: clipWin.popupY
        width: clipWin.cardW
        height: clipWin.cardH

        transform: Scale {
            origin.x: clipCard.width / 2
            origin.y: 0
            xScale: (clipWin.positioned && clipWin.open) ? 1.0 : 0.94
            yScale: (clipWin.positioned && clipWin.open) ? 1.0 : 0.94
            Behavior on xScale { NumberAnimation { duration: Theme.durationSpatial; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
            Behavior on yScale { NumberAnimation { duration: Theme.durationSpatial; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
        }
        Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }

        // Outside-only crisp glass outline + soft halo
        Rectangle {
            x: -3; y: -1; width: parent.width + 6; height: parent.height + 5
            radius: 21; color: "transparent"; border.width: 3; border.color: Qt.rgba(0, 0, 0, 0.07); antialiasing: true
        }
        Rectangle {
            x: -1; y: -1; width: parent.width + 2; height: parent.height + 2
            radius: 19; color: "transparent"; border.width: 1; border.color: Qt.rgba(0, 0, 0, 0.30); antialiasing: true
        }

        GlassFrame {
            anchors.fill: parent
            radius: 18
        }

        MouseArea { anchors.fill: parent }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 12
            spacing: 10

            RowLayout {
                Layout.fillWidth: true
                Text { text: "󰅌 Clipboard"; font.family: Theme.fontFamily; font.pixelSize: 13; font.bold: true; color: Theme.accent }
                Rectangle {
                    visible: clipWin.queueLeft > 0
                    implicitWidth: qLabel.implicitWidth + 16; implicitHeight: 24; radius: 8
                    color: qMouse.containsMouse ? Theme.danger : Theme.surfaceTranslucent
                    border.width: 1; border.color: qMouse.containsMouse ? Theme.danger : Theme.borderTranslucent
                    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }
                    Text { id: qLabel; anchors.centerIn: parent; text: "ráfaga ×" + clipWin.queueLeft + " ✕"; font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true; color: qMouse.containsMouse ? Theme.bg : Theme.accent }
                    MouseArea {
                        id: qMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Quickshell.execDetached(["clip-queue", "clear"]);
                            clipWin.queueLeft = 0;
                        }
                    }
                }
                Item { Layout.fillWidth: true }
                Rectangle {
                    implicitWidth: 60; implicitHeight: 24; radius: 8
                    color: clrM.containsMouse ? Theme.danger : Theme.surfaceTranslucent
                    border.width: 1; border.color: clrM.containsMouse ? Theme.danger : Theme.dividerSubtle
                    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }
                    Text { anchors.centerIn: parent; text: "Clear"; font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true; color: clrM.containsMouse ? Theme.bg : Theme.textMuted }
                    MouseArea {
                        id: clrM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Quickshell.execDetached(["bash", "-c", "cliphist wipe && rm -rf /tmp/cliphist-thumbs"]);
                            clipWin.items = [];
                        }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 36
                radius: 10
                color: Theme.surfaceTranslucent
                border.width: 1; border.color: Theme.borderTranslucent

                TextInput {
                    id: clipSearch
                    anchors.fill: parent
                    anchors.leftMargin: 12; anchors.rightMargin: 12
                    verticalAlignment: TextInput.AlignVCenter
                    font.family: Theme.fontFamily; font.pixelSize: 12; color: Theme.text
                    clip: true
                    onTextChanged: clipWin.filter = text
                    Keys.onEscapePressed: clipWin.open = false
                    Text {
                        visible: clipSearch.text === ""
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Search clipboard..."
                        font.family: Theme.fontFamily; font.pixelSize: 12; color: Theme.textMuted
                    }
                }
            }

            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 6
                model: clipWin.filteredItems

                delegate: Rectangle {
                    required property var modelData
                    width: ListView.view.width
                    implicitHeight: modelData.isImage ? 92 : 56
                    radius: 11
                    color: cMouse.containsMouse ? Theme.surfaceElevated : Theme.surfaceTranslucent
                    border.width: 1
                    border.color: cMouse.containsMouse ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45) : Theme.dividerSubtle
                    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }
                    Behavior on border.color { ColorAnimation { duration: Theme.durationEffectsFast } }

                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: 8
                        spacing: 10

                        Image {
                            visible: modelData.isImage
                            source: modelData.isImage ? ("file://" + modelData.thumb) : ""
                            Layout.preferredWidth: 110
                            Layout.fillHeight: true
                            fillMode: Image.PreserveAspectCrop
                            clip: true
                            cache: false
                        }

                        Text {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            verticalAlignment: Text.AlignVCenter
                            wrapMode: Text.Wrap
                            maximumLineCount: modelData.isImage ? 2 : 3
                            elide: Text.ElideRight
                            text: modelData.isImage ? ("Image • " + modelData.preview.replace("[[ binary data ", "").replace(" ]]", "")) : clipWin.maskSecrets(modelData.preview)
                            font.family: Theme.fontFamily
                            font.pixelSize: 11
                            color: Theme.text
                        }

                        Rectangle {
                            visible: modelData.secret === true
                            implicitWidth: secLabel.implicitWidth + 12; implicitHeight: 18; radius: 6
                            color: Qt.rgba(Theme.danger.r, Theme.danger.g, Theme.danger.b, 0.18)
                            border.width: 1; border.color: Theme.danger
                            Text { id: secLabel; anchors.centerIn: parent; text: "secreto"; font.family: Theme.fontFamily; font.pixelSize: 9; font.bold: true; color: Theme.danger }
                        }
                    }

                    MouseArea {
                        id: cMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Quickshell.execDetached(["bash", "-c", "cliphist decode \"$1\" | wl-copy", "_", modelData.id]);
                            clipWin.open = false;
                        }
                    }
                }
            }
        }
    }
}
