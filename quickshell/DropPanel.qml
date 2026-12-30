import QtQuick
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: drop

    property bool open: false
    property int panelWidth: 340
    property int panelHeight: 360
    property int rightOffset: 10
    property int leftOffset: 10
    property bool alignCenter: false
    property bool alignLeft: false
    // When false, the panel ignores pointer-leave (sticky): stays open
    // until toggled elsewhere (e.g. Home opened via Super, closed by click-outside).
    property bool closeOnLeave: true
    // Initial collapsed width at the top anchor before expanding smoothly like
    // an Ardia Liquid Glass island/popover.
    property int anchorWidth: 120
    property bool animateShape: true
    property real shapeW: 0
    property real shapeH: 0
    property real panelOpacity: 0.0
    property real glideY: -8.0

    readonly property int shadowPad: 10
    readonly property int topPad: 4
    readonly property real shapeX: alignCenter ? (panelWidth - shapeW) / 2
                                    : alignLeft ? 0 : (panelWidth - shapeW)
    readonly property real shapeWinX: shapeX + shadowPad
    readonly property real shapeWinY: topPad + glideY
    default property alias contentData: contentSlot.data

    signal swipeNext()
    signal swipePrev()

    property bool _shown: false
    readonly property bool attached: open || _shown
    property bool _entered: false
    property real _wheelAccum: 0
    property bool _wheelLocked: false

    onOpenChanged: {
        if (open) {
            closeTimer.stop();
            leaveTimer.stop();
            _entered = false;
            _shown = true;
            animateShape = false;
            shapeW = Math.min(panelWidth, Math.max(anchorWidth, Math.round(panelWidth * 0.62)));
            shapeH = Math.min(panelHeight, 34);
            glideY = -8.0;
            panelOpacity = 0.0;
            animateShape = true;
            shapeW = panelWidth;
            shapeH = panelHeight;
            glideY = 0.0;
            panelOpacity = 1.0;
        } else {
            leaveTimer.stop();
            shapeW = Math.min(panelWidth, Math.max(anchorWidth, Math.round(panelWidth * 0.78)));
            shapeH = Math.min(panelHeight, 28);
            glideY = -6.0;
            panelOpacity = 0.0;
            closeTimer.restart();
        }
    }

    // Live content (accordions, lyrics toggle, etc.) retargets smoothly.
    onPanelWidthChanged: if (open) shapeW = panelWidth
    onPanelHeightChanged: if (open) shapeH = panelHeight

    Behavior on shapeW {
        enabled: drop.animateShape
        NumberAnimation {
            duration: drop.open ? Theme.durationSpatial : Theme.durationEffects
            easing.type: Easing.Bezier
            easing.bezierCurve: drop.open ? Theme.curveSpatial : Theme.curveEffects
        }
    }
    Behavior on shapeH {
        enabled: drop.animateShape
        NumberAnimation {
            duration: drop.open ? Theme.durationSpatial : Theme.durationEffects
            easing.type: Easing.Bezier
            easing.bezierCurve: drop.open ? Theme.curveSpatial : Theme.curveEffects
        }
    }
    Behavior on glideY {
        enabled: drop.animateShape
        NumberAnimation {
            duration: drop.open ? Theme.durationSpatial : Theme.durationEffects
            easing.type: Easing.Bezier
            easing.bezierCurve: drop.open ? Theme.curveSpatial : Theme.curveEffects
        }
    }
    Behavior on panelOpacity {
        enabled: drop.animateShape
        NumberAnimation {
            duration: drop.open ? Theme.durationEffects : Theme.durationEffectsFast
            easing.type: Easing.Bezier
            easing.bezierCurve: Theme.curveEffects
        }
    }

    Timer {
        id: closeTimer
        interval: Theme.durationEffects + 40
        onTriggered: drop._shown = false
    }

    // 550ms grace period after pointer leaves the panel
    Timer {
        id: leaveTimer
        interval: 550
        onTriggered: {
            if (drop.closeOnLeave && !panelHover.hovered && drop.open) {
                drop.open = false;
            }
        }
    }

    Timer {
        id: wheelCooldown
        interval: 260
        onTriggered: {
            drop._wheelLocked = false;
            drop._wheelAccum = 0;
        }
    }

    // Always mapped for zero-hitch first open; input is masked strictly to the
    // visible panel rect (click-through when closed).
    mask: Region { item: drop._shown ? clipItem : emptyMask }
    Item { id: emptyMask; x: 0; y: 0; width: 0; height: 0 }

    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell-panel"
    WlrLayershell.exclusionMode: ExclusionMode.Ignore
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

    anchors {
        top: true
        left: drop.alignLeft
        right: !drop.alignCenter && !drop.alignLeft
    }

    margins {
        top: 34
        left: drop.alignLeft ? Math.max(0, drop.leftOffset - drop.shadowPad) : 0
        right: (!drop.alignCenter && !drop.alignLeft) ? Math.max(0, drop.rightOffset - drop.shadowPad) : 0
    }

    implicitWidth: drop.panelWidth + drop.shadowPad * 2
    implicitHeight: drop.panelHeight + drop.topPad + drop.shadowPad + 6
    color: "transparent"

    // Real Niri 3-pass GPU blur clipped tightly to the floating 20px-rounded card
    BackgroundEffect.blurRegion: Region {
        item: blurItem
        radius: Theme.panelRadius
    }

    Item {
        id: blurItem
        readonly property bool active: drop._shown && drop.panelOpacity >= 0.05 && drop.shapeH >= 12
        x: active ? Math.max(0, Math.round(drop.shapeWinX)) : 0
        y: active ? Math.max(0, Math.round(drop.shapeWinY)) : 0
        width: active ? Math.max(1, Math.min(Math.round(drop.shapeW), drop.implicitWidth - x)) : 1
        height: active ? Math.max(1, Math.min(Math.round(drop.shapeH), drop.implicitHeight - y)) : 1
    }

    // Outside-only crisp glass edge definition + soft ambient halo
    // (transparent interior so the blurred glass is never darkened)
    Item {
        visible: drop._shown && drop.panelOpacity > 0.02
        opacity: drop.panelOpacity
        x: drop.shapeWinX
        y: drop.shapeWinY
        width: Math.max(0, drop.shapeW)
        height: Math.max(0, drop.shapeH)

        Rectangle {
            x: -3; y: -1
            width: parent.width + 6
            height: parent.height + 5
            radius: Theme.panelRadius + 3
            color: "transparent"
            border.width: 3
            border.color: Qt.rgba(0, 0, 0, 0.07)
            antialiasing: true
        }
        Rectangle {
            x: -1; y: -1
            width: parent.width + 2
            height: parent.height + 2
            radius: Theme.panelRadius + 1
            color: "transparent"
            border.width: 1
            border.color: Qt.rgba(0, 0, 0, 0.30)
            antialiasing: true
        }
    }

    // Floating Ardia 2 Liquid Glass chrome (translucent fill + specular rim + sheen)
    GlassFrame {
        id: container
        visible: drop._shown && drop.panelOpacity > 0.01
        opacity: drop.panelOpacity
        x: drop.shapeWinX
        y: drop.shapeWinY
        width: Math.max(0, drop.shapeW)
        height: Math.max(0, drop.shapeH)
        radius: Theme.panelRadius
        fillColor: Theme.bgTranslucent
        borderColor: Theme.borderTranslucent
    }

    // Contents pinned at final layout size and smoothly uncovered by the expanding shape
    Item {
        id: clipItem
        x: drop.shapeWinX
        y: drop.shapeWinY
        width: Math.max(0, drop.shapeW)
        height: Math.max(0, drop.shapeH)
        clip: true
        visible: drop._shown && height > 1

        Item {
            id: pinned
            x: -drop.shapeX
            y: 0
            width: drop.panelWidth
            height: drop.panelHeight
            opacity: drop.open ? 1.0 : 0.0
            enabled: drop.open
            Behavior on opacity {
                NumberAnimation {
                    duration: drop.open ? Theme.durationEffects : Theme.durationEffectsFast
                    easing.type: Easing.Bezier
                    easing.bezierCurve: Theme.curveEffects
                }
            }

            HoverHandler {
                id: panelHover
                blocking: false
                onHoveredChanged: {
                    if (!drop.open) return;
                    if (hovered) { drop._entered = true; leaveTimer.stop(); }
                    else if (drop._entered && drop.closeOnLeave) leaveTimer.restart();
                }
            }

            WheelHandler {
                id: hSwipe
                orientation: Qt.Horizontal
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                onWheel: ev => {
                    if (drop._wheelLocked) return;
                    const dx = (ev.pixelDelta && ev.pixelDelta.x !== 0) ? ev.pixelDelta.x : ev.angleDelta.x;
                    const dy = (ev.pixelDelta && ev.pixelDelta.y !== 0) ? ev.pixelDelta.y : ev.angleDelta.y;
                    if (Math.abs(dx) <= Math.abs(dy) || Math.abs(dx) < 1) return;

                    drop._wheelAccum += dx;
                    const threshold = (ev.pixelDelta && ev.pixelDelta.x !== 0) ? 30 : 42;
                    if (Math.abs(drop._wheelAccum) >= threshold) {
                        if (drop._wheelAccum < 0) drop.swipeNext();
                        else drop.swipePrev();
                        drop._wheelLocked = true;
                        drop._wheelAccum = 0;
                        wheelCooldown.restart();
                        ev.accepted = true;
                    }
                }
            }

            Item {
                id: contentSlot
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 14
                anchors.topMargin: 13
                anchors.bottomMargin: 14
            }
        }
    }
}
