import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

PanelWindow {
    id: osdWin

    property bool showing: false
    property bool _shown: false
    property string mode: "bar" // "bar" (volume/brightness) or "text" (bluetooth)
    property string icon: "󰕾"
    property int value: 0
    property bool muted: false
    property string labelText: ""

    onShowingChanged: {
        if (showing) { osdCloseT.stop(); _shown = true; }
        else osdCloseT.restart();
    }
    Timer { id: osdCloseT; interval: Theme.durationEffects + 30; onTriggered: osdWin._shown = false }

    visible: _shown
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell-osd"
    WlrLayershell.exclusionMode: ExclusionMode.Ignore
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    anchors {
        bottom: true
    }

    margins {
        bottom: 36
    }

    implicitWidth: mode === "text" ? Math.max(244, textRow.implicitWidth + 38) : 244
    implicitHeight: 44
    color: "transparent"

    Timer {
        id: hideTimer
        interval: 1800
        onTriggered: osdWin.showing = false
    }

    function showVolume() {
        volProc.running = true;
    }

    function showBrightness() {
        brightProc.running = true;
    }

    function showBluetooth(name, connected) {
        osdWin.mode = "text";
        osdWin.icon = connected ? "󰂱" : "󰂲";
        osdWin.muted = !connected;
        osdWin.labelText = (connected ? "Connected: " : "Disconnected: ") + name;
        osdWin.showing = true;
        hideTimer.restart();
    }

    // Live D-Bus monitor for Bluetooth device connect/disconnect events
    Process {
        id: btMonitor
        command: ["bash", "-c",
            "dbus-monitor --system \"type='signal',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',arg0='org.bluez.Device1'\" 2>/dev/null | " +
            "awk '/^signal /{want=0} index($0,\"path=/org/bluez/\"){p=index($0,\"path=\"); s=substr($0,p+5); dev=substr(s,1,index(s,\";\")-1); want=0} /string \"Connected\"/{want=1; next} want && /boolean[[:space:]]+(true|false)/{if(match($0,/boolean[[:space:]]+(true|false)/,b)){print dev \"|\" b[1]; fflush()}; want=0}'"
        ]
        running: true
        stdout: SplitParser {
            onRead: line => {
                const p = line.trim().split("|");
                if (p.length >= 2 && (p[1] === "true" || p[1] === "false")) {
                    const path = p[0];
                    const conn = (p[1] === "true");
                    const mac = path.replace(/^.*dev_/, "").replace(/_/g, ":");
                    btNameProc.btConn = conn;
                    btNameProc.command = ["bash", "-c", "bluetoothctl info '" + mac + "' 2>/dev/null | awk -F': ' '/Name:/{print $2; exit}'"];
                    btNameProc.running = true;
                }
            }
        }
    }

    Process {
        id: btNameProc
        property bool btConn: true
        stdout: SplitParser {
            onRead: line => {
                const n = line.trim();
                if (n !== "") osdWin.showBluetooth(n, btNameProc.btConn);
            }
        }
    }

    Process {
        id: volProc
        command: ["bash", "-c", "wpctl get-volume @DEFAULT_AUDIO_SINK@"]
        stdout: SplitParser {
            onRead: line => {
                const m = line.match(/Volume:\s*([0-9.]+)/);
                if (m) {
                    const pct = Math.round(parseFloat(m[1]) * 100);
                    const isMuted = line.indexOf("MUTED") !== -1;
                    osdWin.mode = "bar";
                    osdWin.value = pct;
                    osdWin.muted = isMuted;
                    osdWin.icon = isMuted ? "󰖁" : (pct > 50 ? "󰕾" : "󰖀");
                    osdWin.showing = true;
                    hideTimer.restart();
                }
            }
        }
    }

    Process {
        id: brightProc
        command: ["bash", "-c", "brightnessctl -d intel_backlight -m | awk -F, '{gsub(/%/,\"\",$4); print $4}'"]
        stdout: SplitParser {
            onRead: line => {
                const pct = parseInt(line.trim());
                if (!isNaN(pct)) {
                    osdWin.mode = "bar";
                    osdWin.value = pct;
                    osdWin.muted = false;
                    osdWin.icon = "󰃠";
                    osdWin.showing = true;
                    hideTimer.restart();
                }
            }
        }
    }

    Item {
        anchors.fill: parent
        opacity: osdWin.showing ? 1.0 : 0.0
        scale: osdWin.showing ? 1.0 : 0.94
        transform: Translate {
            y: osdWin.showing ? 0 : 12
            Behavior on y {
                NumberAnimation {
                    duration: osdWin.showing ? Theme.durationSpatialFast : Theme.durationEffectsFast
                    easing.type: Easing.Bezier
                    easing.bezierCurve: osdWin.showing ? Theme.curveSpatial : Theme.curveEffects
                }
            }
        }
        Behavior on opacity {
            NumberAnimation {
                duration: osdWin.showing ? Theme.durationEffects : Theme.durationEffectsFast
                easing.type: Easing.Bezier
                easing.bezierCurve: Theme.curveEffects
            }
        }
        Behavior on scale {
            NumberAnimation {
                duration: osdWin.showing ? Theme.durationSpatialFast : Theme.durationEffectsFast
                easing.type: Easing.Bezier
                easing.bezierCurve: Theme.curveSpatial
            }
        }

        GlassFrame {
            anchors.fill: parent
            radius: 22
            fillColor: Theme.osdTranslucent
        }

        // Volume / Brightness bar layout
        RowLayout {
            visible: osdWin.mode === "bar"
            anchors.fill: parent
            anchors.leftMargin: 15
            anchors.rightMargin: 15
            spacing: 10

            Text {
                text: osdWin.icon
                font.family: Theme.fontFamily
                font.pixelSize: 18
                color: osdWin.muted ? Theme.danger : Theme.accent
            }

            Rectangle {
                Layout.fillWidth: true
                height: 6
                radius: 3
                color: Theme.surfaceTranslucent

                Rectangle {
                    width: parent.width * Math.min(1, osdWin.value / 100)
                    height: parent.height
                    radius: 3
                    color: osdWin.muted ? Theme.danger : Theme.accent
                    Behavior on width {
                        NumberAnimation {
                            duration: 120
                            easing.type: Easing.Bezier
                            easing.bezierCurve: Theme.curveSpatialFast
                        }
                    }
                }
            }

            Text {
                text: osdWin.muted ? "OFF" : (osdWin.value + "%")
                font.family: Theme.fontFamily
                font.pixelSize: 11
                font.bold: true
                color: Theme.text
                Layout.preferredWidth: 34
                horizontalAlignment: Text.AlignRight
            }
        }

        // Bluetooth text layout
        RowLayout {
            id: textRow
            visible: osdWin.mode === "text"
            anchors.centerIn: parent
            spacing: 8

            Text {
                text: osdWin.icon
                font.family: Theme.fontFamily
                font.pixelSize: 17
                color: osdWin.muted ? Theme.textMuted : Theme.accent
            }

            Text {
                text: osdWin.labelText
                font.family: Theme.fontFamily
                font.pixelSize: 11
                font.bold: true
                color: Theme.text
            }
        }
    }
}
