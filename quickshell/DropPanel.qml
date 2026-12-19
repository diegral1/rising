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
    // When false, the panel ignores pointer-leave (sticky): it stays open
    // until toggled elsewhere (e.g. Home opened via Super, closed by click-outside).
    property bool closeOnLeave: true
    // The animated form, ported from GodGMN/arch-rice-dotfiles: on open the
    // shape is snapped collapsed onto its bar anchor (anchorWidth at the
    // anchored edge), then grows to full size while contents stay pinned
    // at final position and are uncovered by the growing clip. The window
    // itself NEVER resizes (that hitches on niri: reconfigure + blur
    // recompute + canvas repaints per frame); instead the real niri blur
    // follows the shape via BackgroundEffect.blurRegion.
    property int anchorWidth: 84
    property bool animateShape: true
    property real shapeW: 0
    property real shapeH: 0
    readonly property real shapeX: alignCenter ? (panelWidth - shapeW) / 2
                                    : alignLeft ? 0 : (panelWidth - shapeW)
    // Window is widened by the wing strip(s); shapeWinX is the shape's x
    // in window coordinates (panel-relative shapeX + wing offset).
    readonly property int wingOffset: alignLeft ? 0 : wingSize
    readonly property real shapeWinX: shapeX + wingOffset
    default property alias contentData: contentSlot.data

    signal swipeNext()
    signal swipePrev()

    readonly property int wingSize: 16

    property bool _shown: false
    // True from the moment of opening until the close retract has fully
    // finished (_shown only drops via closeTimer, after shapeH reached 0).
    // The Bar keys its square attached corner off this — keying it off
    // `open` flipped the corner round the instant closing started, while
    // the panel was still retracting underneath, leaving a notch cut
    // between the bar corner and the panel edge.
    readonly property bool attached: open || _shown
    // Auto-close on hover-leave only applies once the pointer has actually
    // entered the panel. Without this, a panel opened from the bar with
    // the cursor still on the icon could vanish (or desync) before a
    // second icon click gets to toggle it closed.
    property bool _entered: false
    property real _wheelAccum: 0
    property bool _wheelLocked: false

    // Assigned rather than bound, so a fresh open can snap onto its anchor
    // before animating out (the repo's Drawers pattern). Bound, the form
    // would start from wherever the last panel left it.
    onOpenChanged: {
        if (open) {
            closeTimer.stop();
            leaveTimer.stop();
            _entered = false;
            _shown = true;
            animateShape = false;
            shapeW = anchorWidth;
            shapeH = 0;
            animateShape = true;
            shapeW = panelWidth;
            shapeH = panelHeight;
            wingsCanvas.requestPaint();
        } else {
            leaveTimer.stop();
            shapeW = anchorWidth;
            shapeH = 0;
            closeTimer.restart();
        }
    }

    // Live content (accordions etc.) retargets the open form smoothly.
    onPanelWidthChanged: if (open) shapeW = panelWidth
    onPanelHeightChanged: if (open) shapeH = panelHeight

    Behavior on shapeW {
        enabled: drop.animateShape
        NumberAnimation {
            duration: Theme.durationSpatial
            easing.type: Easing.Bezier
            easing.bezierCurve: Theme.curveSpatial
        }
    }
    Behavior on shapeH {
        enabled: drop.animateShape
        NumberAnimation {
            duration: Theme.durationSpatial
            easing.type: Easing.Bezier
            easing.bezierCurve: Theme.curveSpatial
        }
    }

    // The surface stays mapped until the retract has finished.
    Timer {
        id: closeTimer
        interval: Theme.durationSpatial + 30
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

    // Always mapped (like the reference shell's drawer and DMS popouts):
    // the surface exists from startup with the shape collapsed, so the
    // first open has no surface-creation hitch. Input is masked to the
    // animated shape rect — empty (click-through) while collapsed.
    mask: Region { item: clipItem }
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell-panel"
    WlrLayershell.exclusionMode: ExclusionMode.Ignore
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

    // Fixed panel bounds (NEVER resized per frame -> locked 144fps GPU smooth + exact (0,0,18,18) Niri blur!)
    anchors {
        top: true
        left: drop.alignLeft
        right: !drop.alignCenter && !drop.alignLeft
    }

    margins {
        top: 44
        left: drop.alignLeft ? drop.leftOffset : 0
        right: (!drop.alignCenter && !drop.alignLeft) ? drop.rightOffset : 0
    }

    implicitWidth: drop.panelWidth + (drop.alignCenter ? drop.wingSize * 2 : drop.wingSize)
    implicitHeight: drop.panelHeight
    color: "transparent"

    // Real niri blur behind the ANIMATED shape (ext-background-effects):
    // the region follows shapeW/shapeH per frame — no surface resize, no
    // halo. Clamped to >=1px: an empty region makes niri fall back to
    // blurring the whole window rect. Clamped to window bounds so the
    // spatial overshoot never spills blur outside the surface.
    BackgroundEffect.blurRegion: Region {
        item: blurItem
        bottomLeftRadius: 18
        bottomRightRadius: 18
    }
    Item {
        id: blurItem
        x: 0
        y: 0
        width: 1
        height: 1
        // Direct binding made the region lead the shape by ~2 frames at
        // peak velocity (region state applies to the previously presented
        // buffer). Copying the shape geometry on frameSwapped — after the
        // frame actually presented — aligns region and buffer exactly,
        // in both directions, with no behaviors in between.
    }

    Connections {
        target: drop
        function onFrameSwapped() {
            blurItem.x = Math.max(0, drop.shapeWinX);
            blurItem.width = Math.max(1, Math.min(drop.shapeW, drop.panelWidth - Math.max(0, drop.shapeX)));
            blurItem.height = Math.max(1, Math.min(drop.shapeH, drop.panelHeight));
        }
    }

    // 16px curved concave wings, drawn INSIDE this surface so they commit
    // in the same frame as the panel shape (a separate wings window lagged
    // a frame behind and visibly detached during the morph).
    Item {
        anchors.fill: parent
        visible: drop.alignCenter
        // Keyed to _shown, not open: the fillet must stay opaque for the
        // whole retract (it travels with the shape edge) and only go away
        // once the shape is gone. Its height is clamped to shapeH below,
        // so it reaches zero exactly with the panel — no leftover tab.
        opacity: drop._shown ? 1.0 : 0.0
        Behavior on opacity {
            NumberAnimation {
                duration: drop.open ? Theme.durationEffects : Theme.durationEffectsFast
                easing.type: Easing.Bezier
                easing.bezierCurve: Theme.curveEffects
            }
        }

        Canvas {
            id: wingL
            width: drop.wingSize
            height: Math.max(0, Math.min(drop.wingSize, drop.shapeH))
            x: drop.shapeWinX - drop.wingSize
            y: 0
            antialiasing: true
            onPaint: {
                var ctx = getContext("2d");
                var s = drop.wingSize;
                ctx.reset();
                ctx.fillStyle = Theme.bgTranslucent;
                ctx.beginPath();
                ctx.moveTo(0, 0);
                ctx.lineTo(s, 0);
                ctx.lineTo(s, s);
                ctx.quadraticCurveTo(s, 0, 0, 0);
                ctx.closePath();
                ctx.fill();
            }
            Connections {
                target: Theme
                function onBgTranslucentChanged() { wingL.requestPaint(); }
            }
            Connections {
                target: drop
                function onShapeHChanged() { wingL.requestPaint(); }
            }
        }

        Canvas {
            id: wingR
            width: drop.wingSize
            height: Math.max(0, Math.min(drop.wingSize, drop.shapeH))
            x: drop.shapeWinX + drop.shapeW
            y: 0
            antialiasing: true
            onPaint: {
                var ctx = getContext("2d");
                var s = drop.wingSize;
                ctx.reset();
                ctx.fillStyle = Theme.bgTranslucent;
                ctx.beginPath();
                ctx.moveTo(0, 0);
                ctx.lineTo(s, 0);
                ctx.quadraticCurveTo(0, 0, 0, s);
                ctx.closePath();
                ctx.fill();
            }
            Connections {
                target: Theme
                function onBgTranslucentChanged() { wingR.requestPaint(); }
            }
            Connections {
                target: drop
                function onShapeHChanged() { wingR.requestPaint(); }
            }
        }
    }

    Canvas {
        id: wingsCanvas
        visible: !drop.alignCenter
        width: drop.wingSize
        height: Math.max(0, Math.min(drop.wingSize, drop.shapeH))
        x: drop.alignLeft ? drop.shapeW : drop.shapeWinX - drop.wingSize
        y: 0
        antialiasing: true
        // _shown, not open — see the center wings above: opaque for the
        // whole retract, gone (height 0) exactly when the shape is.
        opacity: drop._shown ? 1.0 : 0.0
        Behavior on opacity {
            NumberAnimation {
                duration: drop.open ? Theme.durationEffects : Theme.durationEffectsFast
                easing.type: Easing.Bezier
                easing.bezierCurve: Theme.curveEffects
            }
        }

        onPaint: {
            var ctx = getContext("2d");
            var w = width, h = height, s = drop.wingSize;
            ctx.reset();
            if (w <= 0 || h <= 0) return;

            ctx.fillStyle = Theme.bgTranslucent;

            if (!drop.alignLeft) {
                ctx.beginPath();
                ctx.moveTo(0, 0);
                ctx.lineTo(s, 0);
                ctx.lineTo(s, s);
                ctx.quadraticCurveTo(s, 0, 0, 0);
                ctx.closePath();
                ctx.fill();
            }

            if (drop.alignLeft || drop.alignCenter) {
                var rx = drop.alignCenter ? (w - s) : 0;
                ctx.beginPath();
                ctx.moveTo(rx, 0);
                ctx.lineTo(rx + s, 0);
                ctx.quadraticCurveTo(rx, 0, rx, s);
                ctx.closePath();
                ctx.fill();
            }
        }

        Connections {
            target: Theme
            function onBgTranslucentChanged() { wingsCanvas.requestPaint(); }
        }
        Connections {
            target: drop
            function onShapeHChanged() { wingsCanvas.requestPaint(); }
        }
    }

    // The visible form itself: sized/positioned by the animated shape, so
    // the bottom corners stay rounded throughout the unfold and the area
    // outside the shape shows the desktop itself (blurred only inside the
    // shape, via blurRegion above).
    Rectangle {
        id: container
        x: drop.shapeWinX
        y: 0
        width: Math.max(0, drop.shapeW)
        height: Math.max(0, drop.shapeH)
        topLeftRadius: 0
        topRightRadius: 0
        bottomLeftRadius: 18
        bottomRightRadius: 18
        color: Theme.bgTranslucent
    }

    // Contents held at final size, pinned to where the panel ends up: the
    // growing clip simply uncovers them (repo Popover pattern), so nothing
    // reflows, slides or squashes mid-animation. The fade uses the repo's
    // effects-fast curve; input is gated off while closing.
    Item {
        id: clipItem
        x: drop.shapeWinX
        y: 0
        width: Math.max(0, drop.shapeW)
        height: Math.max(0, drop.shapeH)
        clip: true
        visible: height > 0.5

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
                    duration: Theme.durationEffectsFast
                    easing.type: Easing.Bezier
                    easing.bezierCurve: Theme.curveEffects
                }
            }

        // Parent HoverHandler stays true over ALL child buttons, sliders, lists!
        HoverHandler {
            id: panelHover
            blocking: false
            onHoveredChanged: {
                if (!drop.open) return;
                if (hovered) { drop._entered = true; leaveTimer.stop(); }
                else if (drop._entered && drop.closeOnLeave) leaveTimer.restart();
            }
        }

        // Horizontal 2-finger trackpad swipe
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
            anchors.topMargin: 12
            anchors.bottomMargin: 14
        }
        }
    }
}
