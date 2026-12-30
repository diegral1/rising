pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    property string name: "transparent"
    // Raw palette loaded from theme.json (kept clean & dark — no solid-panel lift)
    property color bg: "#0b0c0e"
    property real bgAlpha: 1.0
    property color surface: "#15171b"
    property color surfaceHoverRaw: "#1f2228"
    property color border: "#2e323a"
    property color accent: "#c5cad3"
    property color accent2: "#adb4c0"
    property color text: "#eceef2"
    property color textMuted: "#949aa6"
    property color danger: "#d49494"
    property color success: "#8fbfa3"
    property string wallpaper: ""
    property bool syncRgb: false

    property string fontFamily: "JetBrainsMono Nerd Font"

    // =========================================================================
    // Ardia 2 Liquid Glass Material Tokens (strict layer separation:
    // floating panels wear real GPU blur + translucent tint + 1px specular rim;
    // inner cards/rows/controls use clean neutral washes — never glass-on-glass)
    // =========================================================================
    readonly property bool isBlackout: name === "black"
    readonly property real panelGlassAlpha: isBlackout ? 0.78 : 0.60
    readonly property real osdGlassAlpha: isBlackout ? 0.80 : 0.64

    // Primary floating glass body (over Niri 3-pass GPU blur: passes 3, offset 3.0)
    readonly property color bgTranslucent: Qt.rgba(bg.r, bg.g, bg.b, panelGlassAlpha)
    readonly property color osdTranslucent: Qt.rgba(bg.r, bg.g, bg.b, osdGlassAlpha)

    // Inner surfaces inside Liquid Glass panels: soft neutral translucent washes
    // matching Ardia's quiet_tile / quiet_wash / quiet_hover / quiet_pressed
    readonly property color surfaceTranslucent: Qt.rgba(
        surface.r * 0.45 + 0.55,
        surface.g * 0.45 + 0.55,
        surface.b * 0.45 + 0.55,
        isBlackout ? 0.06 : 0.068
    )
    readonly property color surfaceElevated: Qt.rgba(
        surfaceHoverRaw.r * 0.40 + 0.60,
        surfaceHoverRaw.g * 0.40 + 0.60,
        surfaceHoverRaw.b * 0.40 + 0.60,
        isBlackout ? 0.10 : 0.115
    )
    // Kept as translucent Ardia wash so every existing panel's hover state
    // floats cleanly over blurred Liquid Glass instead of flashing opaque.
    readonly property color surfaceHover: surfaceElevated
    readonly property color surfacePressed: Qt.rgba(1.0, 1.0, 1.0, 0.155)
    readonly property color surfaceWell: Qt.rgba(bg.r, bg.g, bg.b, isBlackout ? 0.55 : 0.36)
    readonly property color popupMenuBg: Qt.rgba(bg.r, bg.g, bg.b, 0.90)

    // Specular 1px glass hairlines & sheen (Ardia SURFACE_GLASS_RIM_DARK)
    readonly property color borderTranslucent: Qt.rgba(1.0, 1.0, 1.0, isBlackout ? 0.10 : 0.13)
    readonly property color dividerSubtle: Qt.rgba(1.0, 1.0, 1.0, 0.085)
    readonly property color glassRimTop: Qt.rgba(1.0, 1.0, 1.0, isBlackout ? 0.15 : 0.22)
    readonly property color glassRimSide: Qt.rgba(1.0, 1.0, 1.0, isBlackout ? 0.06 : 0.09)
    readonly property color glassRimBottom: Qt.rgba(1.0, 1.0, 1.0, isBlackout ? 0.09 : 0.13)
    readonly property color glassSheenTop: Qt.rgba(1.0, 1.0, 1.0, isBlackout ? 0.025 : 0.05)
    readonly property color glassShadow: Qt.rgba(0.0, 0.0, 0.0, 0.40)

    // Barless Top Edge veil & floating dark-glass pill capsules (Ardia 2 contrast
    // over both bright clouds and dark wallpapers, zero boxed bar feel)
    readonly property color topVeilStrong: Qt.rgba(bg.r, bg.g, bg.b, isBlackout ? 0.34 : 0.24)
    readonly property color topVeilMid: Qt.rgba(bg.r, bg.g, bg.b, isBlackout ? 0.18 : 0.13)
    readonly property color topVeilSoft: Qt.rgba(bg.r, bg.g, bg.b, isBlackout ? 0.06 : 0.045)
    readonly property color pillHoverBg: Qt.rgba(bg.r, bg.g, bg.b, 0.30)
    readonly property color pillActiveBg: Qt.rgba(bg.r, bg.g, bg.b, 0.46)
    readonly property color pillBorder: Qt.rgba(1.0, 1.0, 1.0, 0.20)
    readonly property color pillActiveBorder: Qt.rgba(1.0, 1.0, 1.0, 0.30)
    readonly property color textShadow: Qt.rgba(0.0, 0.0, 0.0, 0.78)

    // Geometry tokens harmonized with Niri window-rule (geometry-corner-radius 21)
    readonly property int panelRadius: 20
    readonly property int cardRadius: 13
    readonly property int controlRadius: 9

    // =========================================================================
    // Ardia 2 Motion System — smooth, organic, critically-damped (zero bounce)
    // Ported from Ardia's CubicBezier::EMIL_EASE_OUT / HOVER_CARD / EASE_OUT_STRONG
    // =========================================================================
    readonly property var curveStandard: [0.25, 0.1, 0.25, 1.0, 1, 1]
    readonly property var curveEmphasized: [0.20, 0.0, 0.0, 1.0, 1, 1]
    readonly property var curveSpatial: [0.23, 1.0, 0.32, 1.0, 1, 1]
    readonly property var curveSpatialFast: [0.22, 1.0, 0.36, 1.0, 1, 1]
    readonly property var curveEffects: [0.25, 0.46, 0.45, 0.94, 1, 1]

    readonly property int durationEffectsFast: 110
    readonly property int durationEffects: 170
    readonly property int durationEffectsSlow: 240
    readonly property int durationSpatialFast: 230
    readonly property int durationSpatial: 300

    readonly property int motionMicro: durationEffects
    readonly property int motionSurface: durationSpatial

    readonly property string themeCtl: Quickshell.env("HOME") + "/.config/quickshell/theme-ctl.sh"

    FileView {
        id: themeFile
        path: Quickshell.env("HOME") + "/.config/quickshell/theme.json"
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.parseTheme(text())
    }

    function parseTheme(raw) {
        if (!raw || raw.trim() === "") return;
        try {
            const d = JSON.parse(raw);
            if (d.name) root.name = d.name;
            if (d.bg) root.bg = d.bg;
            if (d.bgAlpha !== undefined) root.bgAlpha = d.bgAlpha;
            if (d.surface) root.surface = d.surface;
            if (d.surfaceHover) root.surfaceHoverRaw = d.surfaceHover;
            if (d.border) root.border = d.border;
            if (d.accent) root.accent = d.accent;
            if (d.accent2) root.accent2 = d.accent2;
            if (d.text) root.text = d.text;
            if (d.textMuted) root.textMuted = d.textMuted;
            if (d.danger) root.danger = d.danger;
            if (d.success) root.success = d.success;
            if (d.wallpaper !== undefined) root.wallpaper = d.wallpaper;
            if (d.syncRgb !== undefined) root.syncRgb = d.syncRgb;
        } catch (e) {
            console.warn("Theme parse error:", e);
        }
    }

    function setPreset(presetName) {
        Quickshell.execDetached([themeCtl, "preset", presetName]);
    }

    function setWallpaper(path) {
        Quickshell.execDetached([themeCtl, "wallpaper", path]);
    }

    function setSyncRgb(enabled) {
        Quickshell.execDetached([themeCtl, "sync-rgb", enabled ? "true" : "false"]);
    }
}
