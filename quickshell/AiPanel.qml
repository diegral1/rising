import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

DropPanel {
    id: aiWin

    panelWidth: 500
    panelHeight: 500
    rightOffset: 10

    onSwipeNext: page = Math.min(1, page + 1)
    onSwipePrev: page = Math.max(0, page - 1)

    property int page: 0 // 0: Limits, 1: Usage
    property var data: ({})
    property string rangeKey: "30"
    property bool loading: true
    property bool rangeMenuOpen: false

    readonly property var range: (data.ranges && data.ranges[aiWin.rangeKey]) ? data.ranges[aiWin.rangeKey] : null
    readonly property var limitGroups: data.limitGroups || []
    readonly property var antigravityGroups: {
        var out = [];
        for (let i = 0; i < limitGroups.length; i++)
            if (String(limitGroups[i].id).indexOf("antigravity") === 0) out.push(limitGroups[i]);
        return out;
    }
    readonly property var opencodeGroup: {
        for (let i = 0; i < limitGroups.length; i++)
            if (limitGroups[i].id === "opencode") return limitGroups[i];
        return null;
    }
    readonly property var extraGroups: {
        var out = [];
        for (let i = 0; i < limitGroups.length; i++) {
            const id = String(limitGroups[i].id);
            if (id.indexOf("antigravity") !== 0 && id !== "opencode") out.push(limitGroups[i]);
        }
        return out;
    }
    readonly property var providers: range ? (range.providers || []).slice(0, 4) : []

    function shade(c, dh, dl) {
        return Qt.hsla((c.hslHue + dh) % 1, c.hslSaturation, Math.max(0.05, Math.min(0.92, c.hslLightness + dl)), 1.0);
    }

    function providerColor(id) {
        if (id === "opencode") return Theme.accent;
        if (id === "antigravity") return Theme.accent2;
        if (String(id).indexOf("antigravity") === 0) return shade(Theme.accent2, 0.10, 0.12);
        if (id === "codex") return Theme.text;
        if (id === "claude") return Theme.danger;
        return Theme.accent;
    }

    function winById(windows, id) {
        if (!windows) return null;
        for (let i = 0; i < windows.length; i++)
            if (windows[i].id === id) return windows[i];
        return null;
    }

    function orderedWindows(windows, ids) {
        var out = [];
        for (let i = 0; i < ids.length; i++) {
            const w = winById(windows, ids[i]);
            if (w) out.push(w);
        }
        return out;
    }

    function pctLeft(w) {
        return w ? (Math.round(w.remainingPercent) + "%") : "—";
    }

    function clusterDefs(group) {
        return [
            { name: "Gemini", outerId: "gemini-5h", innerId: "gemini-weekly" },
            { name: "Claude·GPT", outerId: "3p-5h", innerId: "3p-weekly" }
        ];
    }

    readonly property var ringColors: [Theme.accent, Theme.accent2, shade(Theme.accent, 0.14, 0.10)]
    function ringColor(i) {
        return ringColors[Math.min(ringColors.length - 1, Math.max(0, i || 0))];
    }

    function rangeLabel(k) {
        if (k === "7") return "7D";
        if (k === "30") return "30D";
        if (k === "90") return "90D";
        return "ALL";
    }

    function resetText(w) {
        const s = w ? fmtCountdown(w.resetInMins) : "";
        return s !== "" ? s : "—";
    }

    function shortLabel(w) {
        if (!w) return "";
        const l = String(w.label || "");
        const cut = l.lastIndexOf("·");
        return cut >= 0 ? l.substring(cut + 1).trim() : l;
    }

    function fmtTokens(n) {
        n = Number(n) || 0;
        if (n >= 1e9) return (n / 1e9).toFixed(2).replace(/\.?0+$/, "") + "B";
        if (n >= 1e6) return (n / 1e6).toFixed(n >= 1e8 ? 0 : 1).replace(/\.0$/, "") + "M";
        if (n >= 1e3) return Math.round(n / 1e3) + "K";
        return String(Math.round(n));
    }

    function fmtCost(n) {
        n = Number(n) || 0;
        if (n >= 1000) return "$" + (n / 1000).toFixed(1) + "k";
        return "$" + n.toFixed(2);
    }

    function fmtCountdown(mins) {
        if (mins === null || mins === undefined) return "";
        mins = Math.max(0, Math.floor(Number(mins) || 0));
        const d = Math.floor(mins / 1440);
        const h = Math.floor((mins % 1440) / 60);
        const m = mins % 60;
        if (d > 0) return "↻ " + d + "d " + h + "h";
        if (h > 0) return "↻ " + h + "h " + String(m).padStart(2, "0") + "m";
        return "↻ " + m + "m";
    }

    function fmtUpdated() {
        // Limits page: show when the limits were actually checked
        // (limitsCheckedAt), not readAt — the usage-summary cache time.
        const raw = data.limitsCheckedAt || data.readAt;
        if (!raw) return data.source === "direct" ? "direct scan" : "";
        const d = new Date(raw);
        if (isNaN(d)) return "";
        return "updated " + String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0");
    }

    function refresh() {
        if (usageProc.running) return;
        loading = true;
        usageProc.running = true;
    }

    onOpenChanged: {
        if (open) refresh();
        else rangeMenuOpen = false;
    }
    onDataChanged: Qt.callLater(function() { combinedChart.requestPaint(); })

    Timer {
        interval: 120000
        running: aiWin.open
        repeat: true
        onTriggered: aiWin.refresh()
    }

    Process {
        id: usageProc
        command: ["python3", Quickshell.env("HOME") + "/.config/quickshell/ai-usage.py"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    aiWin.data = JSON.parse(text);
                } catch (e) {
                    console.warn("AI usage parse error:", e);
                }
                aiWin.loading = false;
                Qt.callLater(function() { combinedChart.requestPaint(); });
            }
        }
        onExited: code => {
            aiWin.loading = false;
            if (code !== 0) console.warn("ai-usage.py exited", code);
        }
    }

    // Concentric speedometer rings: rings[0] outermost.
    // Each entry: { w: windowObj, c: color }. Arc = % remaining,
    // white tick = pace (elapsed % of that window).
    function paintCluster(canvas, rings) {
        var ctx = canvas.getContext("2d");
        var w = canvas.width, h = canvas.height;
        ctx.reset();
        if (w <= 0 || h <= 0 || !rings || rings.length === 0) return;
        const cx = w / 2, cy = h / 2;
        const maxR = Math.min(w, h) / 2 - 5;
        const step = 11;
        const start = -Math.PI / 2;

        for (let i = 0; i < rings.length; i++) {
            const win = rings[i].w;
            const col = rings[i].c;
            const r = maxR - i * step;
            if (r < 8) continue;

            ctx.beginPath();
            ctx.arc(cx, cy, r, 0, Math.PI * 2);
            ctx.strokeStyle = Qt.rgba(Theme.border.r, Theme.border.g, Theme.border.b, 0.40);
            ctx.lineWidth = 6;
            ctx.stroke();

            const rem = Math.min(100, Math.max(0, Number(win.remainingPercent) || 0));
            if (rem > 0.5) {
                ctx.beginPath();
                ctx.arc(cx, cy, r, start, start + (rem / 100) * Math.PI * 2);
                ctx.strokeStyle = rem <= 10 ? Theme.danger : col;
                ctx.lineWidth = 6;
                ctx.lineCap = "round";
                ctx.stroke();
            }

            if (win.pacePercent !== null && win.pacePercent !== undefined) {
                const a = start + (Math.min(100, Math.max(0, win.pacePercent)) / 100) * Math.PI * 2;
                ctx.beginPath();
                ctx.moveTo(cx + Math.cos(a) * (r - 5), cy + Math.sin(a) * (r - 5));
                ctx.lineTo(cx + Math.cos(a) * (r + 5), cy + Math.sin(a) * (r + 5));
                ctx.strokeStyle = Theme.text;
                ctx.lineWidth = 2;
                ctx.stroke();
            }
        }
    }

    function paintCombined(canvas, daily) {
        var ctx = canvas.getContext("2d");
        var w = canvas.width, h = canvas.height;
        ctx.reset();
        if (w <= 0 || h <= 0) return;
        const padL = 2, padR = 2, padT = 6, padB = 16;
        const iw = w - padL - padR, ih = h - padT - padB;

        ctx.strokeStyle = Qt.rgba(Theme.border.r, Theme.border.g, Theme.border.b, 0.35);
        ctx.lineWidth = 1;
        for (let i = 0; i <= 3; i++) {
            const y = padT + ih - (ih * i / 3);
            ctx.beginPath(); ctx.moveTo(padL, y); ctx.lineTo(padL + iw, y); ctx.stroke();
        }

        if (!daily || daily.length === 0) return;
        let maxTok = 0, maxCost = 0;
        for (let i = 0; i < daily.length; i++) {
            maxTok = Math.max(maxTok, Number(daily[i].tokens) || 0);
            maxCost = Math.max(maxCost, Number(daily[i].cost) || 0);
        }
        if (maxTok <= 0 && maxCost <= 0) {
            ctx.fillStyle = Theme.textMuted;
            ctx.font = "10px 'JetBrainsMono Nerd Font'";
            ctx.fillText("no usage in range", padL + 4, padT + ih / 2);
            return;
        }
        const n = Math.max(2, daily.length);
        function pts(key, max) {
            const arr = [];
            for (let i = 0; i < daily.length; i++) {
                const v = max > 0 ? (Number(daily[i][key]) || 0) / max : 0;
                arr.push({ x: padL + iw * i / (n - 1), y: padT + ih - v * ih });
            }
            return arr;
        }
        function smoothPath(p) {
            ctx.beginPath();
            ctx.moveTo(p[0].x, p[0].y);
            for (let i = 1; i < p.length - 1; i++) {
                const xc = (p[i].x + p[i + 1].x) / 2;
                const yc = (p[i].y + p[i + 1].y) / 2;
                ctx.quadraticCurveTo(p[i].x, p[i].y, xc, yc);
            }
            if (p.length > 1) ctx.lineTo(p[p.length - 1].x, p[p.length - 1].y);
        }

        const tp = pts("tokens", maxTok);
        smoothPath(tp);
        ctx.lineTo(tp[tp.length - 1].x, padT + ih);
        ctx.lineTo(tp[0].x, padT + ih);
        ctx.closePath();
        const grad = ctx.createLinearGradient(0, padT, 0, padT + ih);
        grad.addColorStop(0, Qt.rgba(Theme.accent2.r, Theme.accent2.g, Theme.accent2.b, 0.30));
        grad.addColorStop(1, Qt.rgba(Theme.accent2.r, Theme.accent2.g, Theme.accent2.b, 0.0));
        ctx.fillStyle = grad;
        ctx.fill();
        smoothPath(tp);
        ctx.strokeStyle = Theme.accent2;
        ctx.lineWidth = 1.6;
        ctx.stroke();

        if (maxCost > 0) {
            smoothPath(pts("cost", maxCost));
            ctx.strokeStyle = Theme.accent;
            ctx.lineWidth = 2;
            ctx.stroke();
        }

        ctx.fillStyle = Theme.textMuted;
        ctx.font = "9px 'JetBrainsMono Nerd Font'";
        function fmtDay(ds) {
            const months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"];
            const parts = String(ds || "").split("-");
            if (parts.length !== 3) return "";
            return months[parseInt(parts[1]) - 1] + " " + parseInt(parts[2]);
        }
        ctx.fillText(fmtDay(daily[0].day), padL, h - 4);
        const lastTxt = fmtDay(daily[daily.length - 1].day);
        ctx.fillText(lastTxt, padL + iw - ctx.measureText(lastTxt).width, h - 4);
    }

    Item {
        anchors.fill: parent

        ColumnLayout {
            anchors.fill: parent
            spacing: 10

            RowLayout {
                Layout.fillWidth: true
                Text { text: "󰚩  AI"; font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.accent }
                Text {
                    text: aiWin.page === 0 ? "LIMITS" : "USAGE"
                    font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.textMuted
                }
                Item { Layout.fillWidth: true }
                Text {
                    text: aiWin.loading ? "loading…" : aiWin.fmtUpdated()
                    font.family: Theme.fontFamily; font.pixelSize: 9
                    color: aiWin.data.stale ? Theme.danger : Theme.textMuted
                }
                Rectangle {
                    implicitWidth: 22; implicitHeight: 22; radius: 7
                    color: refM.containsMouse ? Theme.surfaceHover : Theme.surfaceTranslucent
                    Behavior on color { ColorAnimation { duration: 140 } }
                    Text { anchors.centerIn: parent; text: "󰑐"; font.family: Theme.fontFamily; font.pixelSize: 12; color: Theme.textMuted; opacity: aiWin.loading ? 0.5 : 1.0 }
                    MouseArea { id: refM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: aiWin.refresh() }
                }
            }

            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true

                Row {
                    id: aiPages
                    height: parent.height
                    x: -aiWin.page * parent.width
                    Behavior on x { NumberAnimation { duration: Theme.durationSpatial; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }

                    // === PAGE 0: LIMITS — concentric gauges, no scroll ===
                    ColumnLayout {
                        width: aiPages.parent.width
                        height: aiPages.parent.height
                        spacing: 10

                        // Antigravity accounts side by side: Gemini + Claude/GPT ring clusters
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10

                            Repeater {
                                model: aiWin.antigravityGroups
                                delegate: Rectangle {
                                    id: agCard
                                    required property var modelData
                                    property var grp: modelData
                                    Layout.fillWidth: true
                                    implicitHeight: agCol.implicitHeight + 24
                                    radius: 14; color: Theme.surfaceTranslucent

                                    ColumnLayout {
                                        id: agCol
                                        anchors.fill: parent; anchors.margins: 12; spacing: 8

                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 6
                                            Rectangle { width: 7; height: 7; radius: 4; color: aiWin.providerColor(agCard.grp.id) }
                                            Text {
                                                Layout.fillWidth: true; elide: Text.ElideRight
                                                text: agCard.grp.name
                                                font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.text
                                            }
                                        }

                                        Repeater {
                                            model: aiWin.clusterDefs(agCard.grp)
                                            delegate: RowLayout {
                                                required property var modelData
                                                readonly property var outerWin: aiWin.winById(agCard.grp.windows, modelData.outerId)
                                                readonly property var innerWin: aiWin.winById(agCard.grp.windows, modelData.innerId)
                                                Layout.fillWidth: true; spacing: 10

                                                Canvas {
                                                    id: clusterCanvas
                                                    implicitWidth: 84; implicitHeight: 84
                                                    antialiasing: true
                                                    onPaint: {
                                                        var rings = [];
                                                        if (innerWin) rings.push({ w: innerWin, c: aiWin.providerColor(agCard.grp.id) });
                                                        if (outerWin) rings.push({ w: outerWin, c: aiWin.shade(aiWin.providerColor(agCard.grp.id), 0, 0.18) });
                                                        aiWin.paintCluster(clusterCanvas, rings);
                                                    }
                                                    Connections {
                                                        target: aiWin
                                                        function onDataChanged() { clusterCanvas.requestPaint(); }
                                                    }
                                                }

                                                ColumnLayout {
                                                    Layout.fillWidth: true; spacing: 3
                                                    Text { text: modelData.name; font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.text }
                                                    RowLayout {
                                                        Layout.fillWidth: true; spacing: 5
                                                        Rectangle { width: 6; height: 6; radius: 3; color: aiWin.providerColor(agCard.grp.id) }
                                                        Text { text: "Weekly " + aiWin.pctLeft(innerWin) + " left"; font.family: "Geist Mono"; font.pixelSize: 11; font.bold: true; color: Theme.text }
                                                    }
                                                    Text { Layout.leftMargin: 11; text: aiWin.resetText(innerWin); font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                                    RowLayout {
                                                        Layout.fillWidth: true; spacing: 5
                                                        Rectangle { width: 6; height: 6; radius: 3; color: aiWin.providerColor(agCard.grp.id) }
                                                        Text { text: "5-hour " + aiWin.pctLeft(outerWin) + " left"; font.family: "Geist Mono"; font.pixelSize: 11; font.bold: true; color: Theme.textMuted }
                                                    }
                                                    Text { Layout.leftMargin: 11; text: aiWin.resetText(outerWin); font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // OpenCode Go: 3 concentric rings (5h outer → monthly inner) + legend
                        Rectangle {
                            visible: aiWin.opencodeGroup !== null
                            Layout.fillWidth: true
                            implicitHeight: goCol.implicitHeight + 24
                            radius: 14; color: Theme.surfaceTranslucent

                            RowLayout {
                                id: goCol
                                anchors.fill: parent; anchors.margins: 12; spacing: 14

                                Canvas {
                                    id: goCluster
                                    implicitWidth: 116; implicitHeight: 116
                                    antialiasing: true
                                    onPaint: {
                                        var rings = [];
                                        const wins = aiWin.orderedWindows(aiWin.opencodeGroup ? aiWin.opencodeGroup.windows : [], ["go_monthly", "go_weekly", "go_rolling"]);
                                        const cols = [Theme.accent, Theme.accent2, aiWin.shade(Theme.accent, 0.14, 0.10)];
                                        for (let i = 0; i < wins.length; i++) rings.push({ w: wins[i], c: cols[i] || Theme.accent });
                                        aiWin.paintCluster(goCluster, rings);
                                    }
                                    Connections {
                                        target: aiWin
                                        function onDataChanged() { goCluster.requestPaint(); }
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true; spacing: 7

                                    RowLayout {
                                        spacing: 6
                                        Rectangle { width: 7; height: 7; radius: 4; color: aiWin.providerColor("opencode") }
                                        Text { text: "OpenCode Go"; font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.text }
                                    }

                                    Repeater {
                                        model: aiWin.opencodeGroup ? aiWin.orderedWindows(aiWin.opencodeGroup.windows, ["go_monthly", "go_weekly", "go_rolling"]) : []
                                        delegate: RowLayout {
                                            required property var modelData
                                            required property int index
                                            Layout.fillWidth: true; spacing: 6
                                            Rectangle { width: 6; height: 6; radius: 3; color: aiWin.ringColor(index) }
                                            Text {
                                                Layout.fillWidth: true; elide: Text.ElideRight
                                                text: aiWin.shortLabel(modelData)
                                                font.family: Theme.fontFamily; font.pixelSize: 11; color: Theme.text
                                            }
                                            Text {
                                                visible: aiWin.fmtCountdown(modelData.resetInMins) !== ""
                                                text: aiWin.fmtCountdown(modelData.resetInMins)
                                                font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted
                                            }
                                            Text {
                                                text: aiWin.pctLeft(modelData) + " left"
                                                font.family: "Geist Mono"; font.pixelSize: 11; font.bold: true
                                                color: modelData.remainingPercent <= 10 ? Theme.danger : Theme.text
                                            }
                                        }
                                    }

                                    Text {
                                        text: "outside → in: monthly · weekly · session"
                                        font.family: Theme.fontFamily; font.pixelSize: 8; color: Theme.textMuted; opacity: 0.7
                                    }
                                }
                            }
                        }

                        // Fallback compact rows (e.g. Codex limits from session files)
                        Repeater {
                            model: aiWin.extraGroups
                            delegate: Rectangle {
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: extraCol.implicitHeight + 24
                                radius: 14; color: Theme.surfaceTranslucent

                                ColumnLayout {
                                    id: extraCol
                                    anchors.fill: parent; anchors.margins: 12; spacing: 6

                                    RowLayout {
                                        Layout.fillWidth: true; spacing: 6
                                        Rectangle { width: 7; height: 7; radius: 4; color: aiWin.providerColor(modelData.id) }
                                        Text { text: modelData.name; font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.text }
                                    }

                                    Repeater {
                                        model: modelData.windows
                                        delegate: RowLayout {
                                            required property var modelData
                                            Layout.fillWidth: true; spacing: 6
                                            Text {
                                                Layout.fillWidth: true; elide: Text.ElideRight
                                                text: aiWin.shortLabel(modelData)
                                                font.family: Theme.fontFamily; font.pixelSize: 11; color: Theme.text
                                            }
                                            Text {
                                                visible: aiWin.fmtCountdown(modelData.resetInMins) !== ""
                                                text: aiWin.fmtCountdown(modelData.resetInMins)
                                                font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted
                                            }
                                            Text {
                                                text: aiWin.pctLeft(modelData) + " left"
                                                font.family: "Geist Mono"; font.pixelSize: 11; font.bold: true
                                                color: modelData.remainingPercent <= 10 ? Theme.danger : Theme.text
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Item { Layout.fillHeight: true }

                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            visible: aiWin.limitGroups.length === 0 && !aiWin.loading
                            text: "No limit data available"
                            font.family: Theme.fontFamily; font.pixelSize: 11; color: Theme.textMuted
                        }
                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: "arc = % left · white tick = pace (elapsed in window)"
                            font.family: Theme.fontFamily; font.pixelSize: 8; color: Theme.textMuted; opacity: 0.7
                        }
                    }

                    // === PAGE 1: USAGE — compact, no scroll ===
                    ColumnLayout {
                        width: aiPages.parent.width
                        height: aiPages.parent.height
                        spacing: 10

                        Item {
                            z: 20
                            Layout.fillWidth: true
                            implicitHeight: 38

                            RowLayout {
                                anchors.fill: parent
                                spacing: 10

                                ColumnLayout {
                                    Layout.fillWidth: true; spacing: 1
                                    Text { text: "COST"; font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                    Text { text: aiWin.range ? aiWin.fmtCost(aiWin.range.cost) : "—"; font.family: "Geist Mono"; font.pixelSize: 17; font.bold: true; color: Theme.text }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true; spacing: 1
                                    Text { text: "TOKENS"; font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                    Text { text: aiWin.range ? aiWin.fmtTokens(aiWin.range.tokens) : "—"; font.family: "Geist Mono"; font.pixelSize: 17; font.bold: true; color: Theme.text }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true; spacing: 1
                                    Text { text: "SESSIONS"; font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                    Text { text: aiWin.range ? String(aiWin.range.sessions || 0) : "—"; font.family: "Geist Mono"; font.pixelSize: 17; font.bold: true; color: Theme.text }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true; spacing: 1
                                    Text { text: "CACHE"; font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                    Text { text: aiWin.range ? aiWin.fmtTokens(aiWin.range.cached) : "—"; font.family: Theme.fontFamily; font.pixelSize: 17; font.bold: true; color: Theme.accent2 }
                                }

                                Rectangle {
                                    implicitWidth: 66; implicitHeight: 26; radius: 8
                                    color: rangeBtnM.containsMouse ? Theme.surfaceHover : Theme.surfaceTranslucent
                                    Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }
                                    Row {
                                        anchors.centerIn: parent; spacing: 4
                                        Text { text: aiWin.rangeLabel(aiWin.rangeKey); font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.text }
                                        Text { text: "▾"; font.family: Theme.fontFamily; font.pixelSize: 10; color: Theme.textMuted }
                                    }
                                    MouseArea {
                                        id: rangeBtnM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                        onClicked: aiWin.rangeMenuOpen = !aiWin.rangeMenuOpen
                                    }
                                }
                            }

                            Rectangle {
                                visible: opacity > 0.01
                                opacity: aiWin.rangeMenuOpen ? 1.0 : 0.0
                                scale: aiWin.rangeMenuOpen ? 1.0 : 0.94
                                z: 10
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 42
                                implicitWidth: 76
                                implicitHeight: rangeMenuCol.implicitHeight + 12
                                radius: 10
                                color: Theme.popupMenuBg
                                border.width: 1
                                border.color: Theme.borderTranslucent
                                Behavior on opacity { NumberAnimation { duration: Theme.durationEffectsFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveEffects } }
                                Behavior on scale { NumberAnimation { duration: Theme.durationSpatialFast; easing.type: Easing.Bezier; easing.bezierCurve: Theme.curveSpatial } }

                                ColumnLayout {
                                    id: rangeMenuCol
                                    anchors.fill: parent; anchors.margins: 6; spacing: 2

                                    Repeater {
                                        model: [ { k: "7", l: "7D" }, { k: "30", l: "30D" }, { k: "90", l: "90D" }, { k: "0", l: "ALL" } ]
                                        delegate: Rectangle {
                                            required property var modelData
                                            Layout.fillWidth: true; implicitHeight: 22; radius: 6
                                            color: aiWin.rangeKey === modelData.k ? Theme.accent : (rangeOptM.containsMouse ? Theme.surfaceTranslucent : "transparent")
                                            Behavior on color { ColorAnimation { duration: Theme.durationEffectsFast } }
                                            Text {
                                                anchors.centerIn: parent; text: modelData.l
                                                font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true
                                                color: aiWin.rangeKey === modelData.k ? Theme.bg : Theme.textMuted
                                            }
                                            MouseArea {
                                                id: rangeOptM; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                onClicked: { aiWin.rangeKey = modelData.k; aiWin.rangeMenuOpen = false; }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true; implicitHeight: 124
                            radius: 14; color: Theme.surfaceTranslucent
                            ColumnLayout {
                                anchors.fill: parent; anchors.margins: 12; spacing: 4
                                RowLayout {
                                    Layout.fillWidth: true
                                    Text { text: "Daily"; font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.text }
                                    Item { Layout.fillWidth: true }
                                    RowLayout {
                                        spacing: 4
                                        Rectangle { width: 10; height: 3; radius: 2; color: Theme.accent }
                                        Text { text: "cost"; font.family: Theme.fontFamily; font.pixelSize: 10; color: Theme.textMuted }
                                    }
                                    RowLayout {
                                        spacing: 4
                                        Rectangle { width: 10; height: 3; radius: 2; color: Theme.accent2 }
                                        Text { text: "tokens"; font.family: Theme.fontFamily; font.pixelSize: 10; color: Theme.textMuted }
                                    }
                                }
                                Canvas {
                                    id: combinedChart
                                    Layout.fillWidth: true; Layout.fillHeight: true
                                    antialiasing: true
                                    onPaint: aiWin.paintCombined(combinedChart, aiWin.range ? aiWin.range.daily : [])
                                    Connections {
                                        target: aiWin
                                        function onDataChanged() { combinedChart.requestPaint(); }
                                        function onRangeKeyChanged() { combinedChart.requestPaint(); }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            visible: aiWin.providers.length > 0
                            Layout.fillWidth: true
                            implicitHeight: breakdownCol.implicitHeight + 20
                            radius: 14; color: Theme.surfaceTranslucent

                            ColumnLayout {
                                id: breakdownCol
                                anchors.fill: parent; anchors.margins: 10; spacing: 4

                                Text { text: "Providers"; font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.text }

                                Repeater {
                                    model: aiWin.providers
                                    delegate: RowLayout {
                                        required property var modelData
                                        Layout.fillWidth: true; spacing: 6
                                        Rectangle { width: 6; height: 6; radius: 3; color: aiWin.providerColor(modelData.id) }
                                        Text { text: modelData.name; font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.text }
                                        Text { text: (modelData.sessions || 0) + " sess"; font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                        Item { Layout.fillWidth: true }
                                        Text { text: aiWin.fmtTokens(modelData.tokens); font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                        Text { text: aiWin.fmtCost(modelData.cost); font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true; color: Theme.text }
                                    }
                                }

                                Rectangle {
                                    visible: aiWin.range && aiWin.range.models && aiWin.range.models.length > 0
                                    Layout.fillWidth: true; height: 1; color: Theme.borderTranslucent
                                }

                                Text {
                                    visible: aiWin.range && aiWin.range.models && aiWin.range.models.length > 0
                                    text: "Top models"; font.family: Theme.fontFamily; font.pixelSize: 11; font.bold: true; color: Theme.text
                                }

                                Repeater {
                                    model: (aiWin.range && aiWin.range.models) ? aiWin.range.models.slice(0, 6) : []
                                    delegate: RowLayout {
                                        required property var modelData
                                        Layout.fillWidth: true; spacing: 6
                                        Rectangle { width: 6; height: 6; radius: 3; color: aiWin.providerColor(modelData.id) }
                                        Text {
                                            Layout.fillWidth: true; elide: Text.ElideRight
                                            text: modelData.model
                                            font.family: Theme.fontFamily; font.pixelSize: 10; color: Theme.text
                                        }
                                        Text { text: aiWin.fmtTokens(modelData.tokens); font.family: Theme.fontFamily; font.pixelSize: 9; color: Theme.textMuted }
                                        Text { text: aiWin.fmtCost(modelData.cost); font.family: Theme.fontFamily; font.pixelSize: 10; font.bold: true; color: Theme.text }
                                    }
                                }
                            }
                        }

                        Item { Layout.fillHeight: true }

                        Text {
                            visible: !aiWin.loading && !aiWin.data.hasData
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: "No AI usage found yet"
                            font.family: Theme.fontFamily; font.pixelSize: 11; color: Theme.textMuted
                        }
                    }
                }
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: 8

                Repeater {
                    model: 2
                    delegate: Rectangle {
                        required property int index
                        readonly property bool active: aiWin.page === index
                        implicitWidth: active ? 22 : 7; implicitHeight: 7; radius: 4
                        color: active ? Theme.accent : Qt.rgba(Theme.textMuted.r, Theme.textMuted.g, Theme.textMuted.b, 0.45)
                        Behavior on implicitWidth { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on color { ColorAnimation { duration: 180 } }
                        MouseArea {
                            anchors.fill: parent; anchors.margins: -6; cursorShape: Qt.PointingHandCursor
                            onClicked: aiWin.page = index
                        }
                    }
                }
            }
        }
    }
}
