import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    function closeAll(except) {
        if (except !== "calendar") calendar.open = false;
        if (except !== "battery") battery.open = false;
        if (except !== "monitor") monitor.open = false;
        if (except !== "themes") wallCarousel.open = false;
        if (except !== "home") home.open = false;
        if (except !== "media") media.open = false;
        if (except !== "ai") ai.open = false;
        if (except !== "software") software.open = false;
        if (except !== "launcher") launcher.open = false;
        if (except !== "clipboard") clipboard.open = false;
        if (except !== "session") sessionMenu.open = false;
        if (except !== "tray") trayMenu.closeMenu();
    }

    Bar {
        id: bar
        calendarActive: calendar.open
        batteryActive: battery.open
        monitorActive: monitor.open
        homeActive: home.open
        mediaActive: media.open
        aiActive: ai.open
        softwareActive: software.open
        onToggleCalendar: { closeAll("calendar"); calendar.open = !calendar.open; }
        onToggleBattery: { closeAll("battery"); battery.open = !battery.open; }
        onToggleMonitor: { closeAll("monitor"); monitor.open = !monitor.open; }
        onToggleHome: { closeAll("home"); home.stickyMode = false; home.open = !home.open; }
        onToggleMedia: { closeAll("media"); media.open = !media.open; }
        onToggleAi: { closeAll("ai"); ai.open = !ai.open; }
        onToggleSoftware: { closeAll("software"); software.open = !software.open; }
        onOpenTrayMenu: (item, anchorX) => { closeAll("tray"); trayMenu.openFor(item, anchorX); }
    }

    CalendarPopup { id: calendar }
    BatteryPanel { id: battery }
    MonitorPanel { id: monitor }
    WallpaperCarousel { id: wallCarousel }
    HomePanel {
        id: home
        onOpenThemes: {
            closeAll("themes");
            wallCarousel.open = true;
        }
    }
    // Click-outside catcher for Super-opened Home (stickyMode): two
    // transparent windows covering the screen EXCEPT the floating panel rect
    // (top strip y<44 stays with the Bar, so the gear still toggles).
    PanelWindow {
        id: homeOutsideLeft
        visible: home.open && home.stickyMode
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell-home-outside"
        WlrLayershell.exclusionMode: ExclusionMode.Ignore
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        anchors { top: true; bottom: true; left: true; right: true }
        margins {
            top: 34
            right: home.panelWidth + home.rightOffset + 8
        }
        color: "transparent"
        MouseArea { anchors.fill: parent; onClicked: home.open = false }
    }
    PanelWindow {
        id: homeOutsideBelow
        visible: home.open && home.stickyMode
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell-home-outside"
        WlrLayershell.exclusionMode: ExclusionMode.Ignore
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        anchors { top: true; bottom: true; left: true; right: true }
        margins { top: 36 + home.panelHeight + 8 }
        color: "transparent"
        MouseArea { anchors.fill: parent; onClicked: home.open = false }
    }
    MediaPanel { id: media }
    AiPanel { id: ai }
    SoftwarePanel { id: software }
    Launcher { id: launcher }
    Clipboard { id: clipboard }
    SessionMenu { id: sessionMenu }
    TrayMenu { id: trayMenu }
    Notifications { id: notifications }
    Osd { id: osd }
    ColorPicker { id: colorPicker }
    RegionSelect { id: regionSelect }

    IpcHandler {
        target: "shell"

        function launcher() { closeAll("launcher"); launcher.open = !launcher.open; }
        function clipboard() { closeAll("clipboard"); clipboard.open = !clipboard.open; }
        function session() { closeAll("session"); sessionMenu.open = !sessionMenu.open; }
        // Super tap: sticky Home — no mouse-leave close, click-outside closes.
        function hub() { closeAll("home"); if (!home.open) home.stickyMode = true; home.open = !home.open; }
        function monitor() { closeAll("monitor"); monitor.open = !monitor.open; }
        function calendar() { closeAll("calendar"); calendar.open = !calendar.open; }
        function themes() { closeAll("themes"); wallCarousel.open = !wallCarousel.open; }
        function media() { closeAll("media"); media.open = !media.open; }
        function ai() { closeAll("ai"); ai.open = !ai.open; }
        function software() { closeAll("software"); software.open = !software.open; }
        function osdVolume() { osd.showVolume(); }
        function osdBrightness() { osd.showBrightness(); }
        function mediaAction(act: string): void { bar.showMediaAction(act); }
        function colorPicker() { closeAll(""); colorPicker.startPick(); }
        function regionShot() { closeAll(""); regionSelect.start("shot"); }
        function regionOcr() { closeAll(""); regionSelect.start("ocr"); }
    }
}
