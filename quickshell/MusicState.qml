pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    property bool active: false
    property string source: ""
    property string identity: ""
    property string tabId: ""
    property string title: ""
    property string artist: ""
    property string album: ""
    property string state: "none"
    property bool playing: false
    property real position: 0
    property real duration: 0
    property real rate: 0
    property string artUrl: ""
    property double updatedAtMs: 0

    readonly property string ctlBin: Quickshell.env("HOME") + "/.local/bin/music-ctl"

    function livePosition() {
        if (!active) return 0;
        let pos = position;
        if (playing && rate > 0 && updatedAtMs > 0) {
            const elapsed = Math.max(0, (Date.now() - updatedAtMs) / 1000.0);
            pos = position + elapsed * rate;
        }
        if (duration > 0) pos = Math.min(duration, pos);
        return Math.max(0, pos);
    }

    function togglePlaying() {
        Quickshell.execDetached([ctlBin, "play-pause"]);
    }

    function next() {
        Quickshell.execDetached([ctlBin, "next"]);
    }

    function previous() {
        Quickshell.execDetached([ctlBin, "previous"]);
    }

    Process {
        id: watchProc
        command: [root.ctlBin, "watch"]
        running: true
        stdout: SplitParser {
            onRead: line => root.applyLine(line)
        }
        onExited: restartTimer.start()
    }

    Timer {
        id: restartTimer
        interval: 2000
        onTriggered: watchProc.running = true
    }

    function applyLine(line) {
        if (!line || line.trim() === "") return;
        try {
            const d = JSON.parse(line);
            root.active = !!d.active;
            root.source = d.source || "";
            root.identity = d.identity || "";
            root.tabId = d.tab || "";
            root.title = d.title || "";
            root.artist = d.artist || "";
            root.album = d.album || "";
            root.state = d.state || "none";
            root.playing = !!d.playing;
            root.position = Number(d.position || 0);
            root.duration = Number(d.duration || 0);
            root.rate = Number(d.rate || 0);
            root.artUrl = d.artUrl || "";
            root.updatedAtMs = Number(d.updatedAt || Date.now());
        } catch (e) {}
    }
}
