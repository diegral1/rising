import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris

DropPanel {
    id: mediaWin

    panelWidth: 360
    panelHeight: showLyrics ? 300 : 220
    rightOffset: 10

    function isMusicPlayer(p) {
        if (!p) return false;
        const id = ((p.identity || "") + " " + (p.dbusName || "") + " " + (p.desktopEntry || "")).toLowerCase();
        // Exclude browsers so YouTube/videos never show up
        if (id.indexOf("chrom") !== -1 || id.indexOf("ardia") !== -1 || id.indexOf("firefox") !== -1 || id.indexOf("brave") !== -1 || id.indexOf("zen") !== -1 || id.indexOf("mpv") !== -1 || id.indexOf("vlc") !== -1) return false;
        return (id.indexOf("spotifast") !== -1 || id.indexOf("zapfast") !== -1 || id.indexOf("spotify") !== -1 || id.indexOf("mpd") !== -1 || id.indexOf("music") !== -1 || id.indexOf("cider") !== -1 || id.indexOf("amberol") !== -1 || id.indexOf("rhythmbox") !== -1);
    }

    readonly property var player: {
        const list = Mpris.players.values;
        if (!list || list.length === 0) return null;
        let firstMusic = null;
        for (let i = 0; i < list.length; i++) {
            if (!isMusicPlayer(list[i])) continue;
            if (list[i].playbackState === MprisPlaybackState.Playing) return list[i];
            if (!firstMusic && (list[i].trackTitle || "") !== "") firstMusic = list[i];
        }
        return firstMusic;
    }

    property real curPos: 0
    readonly property real totalLen: player && player.length > 0 ? player.length : 1

    // --- Synced lyrics (LRCLib), shown in-panel when toggled on ---
    property bool showLyrics: false
    property var lyricsLines: []
    property string lyricsState: "idle" // idle | loading | synced | plain | none
    property string lyricsKey: ""
    property int currentLyricIndex: -1
    // Line actually on screen (crossfades to currentLyricIndex; fixed
    // slots, never scrolls — the active line always stays centred).
    property int displayLyricIndex: 0

    function lyricText(idx) {
        return (idx >= 0 && idx < lyricsLines.length) ? lyricsLines[idx].text : "";
    }

    function updateLyricIndex() {
        if (lyricsState !== "synced") return;
        let idx = -1;
        for (let i = 0; i < lyricsLines.length; i++) {
            if (lyricsLines[i].time <= curPos) idx = i;
            else break;
        }
        currentLyricIndex = idx;
    }

    onCurrentLyricIndexChanged: {
        if (showLyrics && lyricsState === "synced") {
            displayLyricIndex = currentLyricIndex;
            lyrRise.restart();
        }
    }

    // New line rises into place (no dip/breathe): contents swap instantly,
    // the column slides up 10px while fading in.
    ParallelAnimation {
        id: lyrRise
        NumberAnimation { target: lyricsCol; property: "opacity"; from: 0.45; to: 1; duration: 260; easing.type: Easing.OutCubic }
        NumberAnimation { target: lyrShift; property: "y"; from: 10; to: 0; duration: 320; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial }
    }

    function trackKey() {
        if (!player) return "";
        return (player.trackArtist || "") + "|" + (player.trackTitle || "") + "|" + (player.trackAlbum || "");
    }

    function fetchLyrics() {
        if (!player) return;
        const key = trackKey();
        if (key === lyricsKey && lyricsState !== "idle") return;
        lyricsKey = key;
        lyricsState = "loading";
        lyricsLines = [];
        currentLyricIndex = -1;
        const url = "https://lrclib.net/api/get?artist_name=" + encodeURIComponent(player.trackArtist || "")
            + "&track_name=" + encodeURIComponent(player.trackTitle || "")
            + "&album_name=" + encodeURIComponent(player.trackAlbum || "");
        if (lyricProc.running) lyricProc.running = false;
        lyricProc.command = ["curl", "-s", "-m", "10", "-A", "qs-shell-lyrics/1.0", url];
        lyricProc.running = true;
    }

    function parseLyrics(text) {
        let d = null;
        try { d = JSON.parse(text); } catch (e) { d = null; }
        if (!d || d.instrumental) { lyricsState = "none"; return; }
        const lines = [];
        if (d.syncedLyrics) {
            const re = /^\[(\d+):(\d+(?:\.\d+)?)\](.*)$/;
            const raw = String(d.syncedLyrics).split("\n");
            for (let i = 0; i < raw.length; i++) {
                const m = raw[i].match(re);
                // Skip empty lines (instrumental gaps): the previous line
                // stays on screen through the gap instead of a blank slot.
                if (m && m[3].trim() !== "") lines.push({ time: parseInt(m[1]) * 60 + parseFloat(m[2]), text: m[3].trim() });
            }
        }
        if (lines.length > 0) {
            lyricsLines = lines;
            lyricsState = "synced";
            return;
        }
        if (d.plainLyrics) {
            const raw = String(d.plainLyrics).split("\n");
            for (let i = 0; i < raw.length; i++) lines.push({ time: -1, text: raw[i] });
            lyricsLines = lines;
            lyricsState = "plain";
            displayLyricIndex = lines.length > 1 ? 1 : 0;
            return;
        }
        lyricsState = "none";
    }

    Process {
        id: lyricProc
        stdout: StdioCollector {
            onStreamFinished: mediaWin.parseLyrics(text)
        }
        onExited: code => {
            if (code !== 0 && mediaWin.lyricsState === "loading") mediaWin.lyricsState = "none";
        }
    }

    Timer {
        interval: mediaWin.showLyrics ? 250 : 1000
        running: mediaWin.open && mediaWin.player !== null
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (mediaWin.player) {
                mediaWin.curPos = mediaWin.player.position || 0;
                if (mediaWin.showLyrics) {
                    if (mediaWin.trackKey() !== mediaWin.lyricsKey) mediaWin.fetchLyrics();
                    mediaWin.updateLyricIndex();
                }
            }
        }
    }

    function fmtTime(sec) {
        const s = Math.max(0, Math.floor(sec));
        const m = Math.floor(s / 60);
        const r = s % 60;
        return m + ":" + String(r).padStart(2, "0");
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 10

        // Album Art + Metadata. Collapses away (height + fade) while the
        // lyrics are on, handing its space to the lyrics area below;
        // progress and transport controls stay put throughout.
        Item {
            Layout.fillWidth: true
            implicitHeight: mediaWin.showLyrics ? 0 : 82
            clip: true
            opacity: mediaWin.showLyrics ? 0 : 1
            Behavior on implicitHeight { NumberAnimation { duration: Theme.durationSpatialFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
            Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }

        RowLayout {
            anchors.fill: parent
            spacing: 14

            // Rounded Album Art
            Item {
                implicitWidth: 82
                implicitHeight: 82

                Canvas {
                    id: artCanvas
                    anchors.fill: parent
                    antialiasing: true
                    property string artSrc: mediaWin.player && mediaWin.player.trackArtUrl ? mediaWin.player.trackArtUrl : ""
                    onArtSrcChanged: if (artSrc !== "") loadImage(artSrc); else requestPaint();
                    onImageLoaded: requestPaint()
                    onPaint: {
                        var ctx = getContext("2d");
                        var w = width, h = height, r = 14;
                        ctx.reset();
                        ctx.save();
                        ctx.beginPath();
                        ctx.moveTo(r, 0); ctx.lineTo(w - r, 0); ctx.quadraticCurveTo(w, 0, w, r);
                        ctx.lineTo(w, h - r); ctx.quadraticCurveTo(w, h, w - r, h);
                        ctx.lineTo(r, h); ctx.quadraticCurveTo(0, h, 0, h - r);
                        ctx.lineTo(0, r); ctx.quadraticCurveTo(0, 0, r, 0);
                        ctx.closePath();
                        ctx.clip();

                        ctx.fillStyle = Theme.surfaceTranslucent;
                        ctx.fillRect(0, 0, w, h);
                        if (artSrc !== "" && isImageLoaded(artSrc)) {
                            ctx.drawImage(artSrc, 0, 0, w, h);
                        }
                        ctx.restore();
                    }
                }

                Text {
                    visible: !mediaWin.player || !mediaWin.player.trackArtUrl
                    anchors.centerIn: parent
                    text: "󰎆"
                    font.family: Theme.fontFamily
                    font.pixelSize: 28
                    color: Theme.accent
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4

                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: mediaWin.player ? (mediaWin.player.identity || "Media") : "No Media"
                    font.family: Theme.fontFamily
                    font.pixelSize: 9
                    font.bold: true
                    color: Theme.accent
                }

                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: mediaWin.player ? (mediaWin.player.trackTitle || "Unknown Title") : "Nothing playing"
                    font.family: Theme.fontFamily
                    font.pixelSize: 13
                    font.bold: true
                    color: Theme.text
                }

                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: mediaWin.player ? (mediaWin.player.trackArtist || "") : ""
                    font.family: Theme.fontFamily
                    font.pixelSize: 11
                    color: Theme.textMuted
                }

                Text {
                    visible: mediaWin.player && (mediaWin.player.trackAlbum || "") !== ""
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: mediaWin.player ? (mediaWin.player.trackAlbum || "") : ""
                    font.family: Theme.fontFamily
                    font.pixelSize: 10
                    color: Qt.rgba(Theme.textMuted.r, Theme.textMuted.g, Theme.textMuted.b, 0.75)
                }
            }
        }

        } // header wrap

        // Lyrics area: grows into the header's space while on.
        Item {
            Layout.fillWidth: true
            implicitHeight: mediaWin.showLyrics ? 168 : 0
            clip: true
            opacity: mediaWin.showLyrics ? 1 : 0
            Behavior on implicitHeight { NumberAnimation { duration: Theme.durationSpatialFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }
            Behavior on opacity { NumberAnimation { duration: Theme.durationEffects; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }

            ColumnLayout {
                id: lyricsCol
                anchors.centerIn: parent
                width: parent.width - 8
                spacing: 2
                transform: Translate { id: lyrShift; y: 0 }

                Text {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 36
                    verticalAlignment: Text.AlignVCenter
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    text: mediaWin.lyricText(mediaWin.displayLyricIndex - 1)
                    font.family: Theme.fontFamily; font.pixelSize: 13; color: Theme.textMuted; opacity: 0.55
                }
                Text {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 58
                    verticalAlignment: Text.AlignVCenter
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    text: mediaWin.lyricText(mediaWin.displayLyricIndex)
                    font.family: Theme.fontFamily; font.pixelSize: 17; font.bold: true; color: Theme.accent
                }
                Text {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 36
                    verticalAlignment: Text.AlignVCenter
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    text: mediaWin.lyricText(mediaWin.displayLyricIndex + 1)
                    font.family: Theme.fontFamily; font.pixelSize: 13; color: Theme.textMuted; opacity: 0.55
                }
            }

            // Soft edge fades so neighbouring lines melt in/out.
            Rectangle {
                anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
                height: 26; z: 2
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.42) }
                    GradientStop { position: 1.0; color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0) }
                }
            }
            Rectangle {
                anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                height: 26; z: 2
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0) }
                    GradientStop { position: 1.0; color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.42) }
                }
            }

            Text {
                anchors.centerIn: parent
                visible: mediaWin.lyricsState === "loading"
                text: "Searching lyrics…"
                font.family: Theme.fontFamily; font.pixelSize: 12; color: Theme.textMuted
            }
            Text {
                anchors.centerIn: parent
                visible: mediaWin.lyricsState === "none"
                text: "No lyrics found for this song"
                font.family: Theme.fontFamily; font.pixelSize: 12; color: Theme.textMuted
            }
        }

        // Progress Bar
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4

            Rectangle {
                Layout.fillWidth: true
                height: 5
                radius: 3
                color: Theme.surfaceTranslucent

                Rectangle {
                    width: parent.width * Math.min(1, Math.max(0, mediaWin.curPos / mediaWin.totalLen))
                    height: parent.height
                    radius: 3
                    color: Theme.accent
                    Behavior on width { NumberAnimation { duration: 300 } }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Text { text: mediaWin.fmtTime(mediaWin.curPos); font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                Item { Layout.fillWidth: true }

                Rectangle {
                    implicitWidth: 80; implicitHeight: 20; radius: 10
                    color: mediaWin.showLyrics ? Theme.accent : (lyrBtnM.containsMouse ? Theme.surfaceHover : Theme.surfaceTranslucent)
                    Behavior on color { ColorAnimation { duration: Theme.durationEffects } }
                    Text {
                        anchors.centerIn: parent
                        text: "♪ LYRICS"
                        font.family: Theme.fontFamily; font.pixelSize: 9; font.bold: true
                        color: mediaWin.showLyrics ? Theme.bg : Theme.textMuted
                    }
                    MouseArea {
                        id: lyrBtnM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            mediaWin.showLyrics = !mediaWin.showLyrics;
                            if (mediaWin.showLyrics) {
                                mediaWin.fetchLyrics();
                                mediaWin.updateLyricIndex();
                                if (mediaWin.lyricsState === "synced")
                                    mediaWin.displayLyricIndex = mediaWin.currentLyricIndex;
                            }
                        }
                    }
                }

                Text { text: mediaWin.player && mediaWin.player.length > 0 ? mediaWin.fmtTime(mediaWin.player.length) : "--:--"; font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
            }
        }

        // Transport Controls: Prev · Play/Pause · Next
        RowLayout {
            Layout.alignment: Qt.AlignHCenter
            spacing: 18

            Rectangle {
                implicitWidth: 36; implicitHeight: 36; radius: 18
                color: prevBtnM.containsMouse ? Theme.surfaceHover : Theme.surfaceTranslucent
                Behavior on color { ColorAnimation { duration: 140 } }
                Text { anchors.centerIn: parent; text: "󰒮"; font.family: Theme.fontFamily; font.pixelSize: 16; color: Theme.text }
                MouseArea {
                    id: prevBtnM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                    onClicked: if (mediaWin.player) mediaWin.player.previous()
                }
            }

            Rectangle {
                implicitWidth: 44; implicitHeight: 44; radius: 22
                color: Theme.accent
                Text {
                    anchors.centerIn: parent
                    text: (mediaWin.player && mediaWin.player.playbackState === MprisPlaybackState.Playing) ? "󰏤" : "󰐊"
                    font.family: Theme.fontFamily; font.pixelSize: 20; color: Theme.bg
                }
                MouseArea {
                    anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                    onClicked: if (mediaWin.player) mediaWin.player.togglePlaying()
                }
            }

            Rectangle {
                implicitWidth: 36; implicitHeight: 36; radius: 18
                color: nextBtnM.containsMouse ? Theme.surfaceHover : Theme.surfaceTranslucent
                Behavior on color { ColorAnimation { duration: 140 } }
                Text { anchors.centerIn: parent; text: "󰒭"; font.family: Theme.fontFamily; font.pixelSize: 16; color: Theme.text }
                MouseArea {
                    id: nextBtnM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                    onClicked: if (mediaWin.player) mediaWin.player.next()
                }
            }
        }
    }
}
