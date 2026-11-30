import AppKit
import QuartzCore

/// Full-screen click-through transparent window that renders expanding ripple rings on mouse clicks.
/// Intentionally NOT excluded from ScreenCaptureKit so click highlights appear cleanly in the recording.
@MainActor
final class ClickHighlightOverlay {
    private var window: NSWindow?
    private var canvasView: ClickRippleView?
    private var globalMonitor: Any?
    private var localMonitor: Any?

    func start(on screen: NSScreen) {
        stop()

        let win = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        win.backgroundColor = .clear
        win.isOpaque = false
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .statusBar
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = ClickRippleView(frame: CGRect(origin: .zero, size: screen.frame.size))
        win.contentView = view
        win.orderFrontRegardless()

        self.window = win
        self.canvasView = view

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                self?.handleClick(event: event, screen: screen)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                self?.handleClick(event: event, screen: screen)
            }
            return event
        }
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        window?.orderOut(nil)
        window = nil
        canvasView = nil
    }

    private func handleClick(event: NSEvent, screen: NSScreen) {
        let screenPoint = NSEvent.mouseLocation
        guard screen.frame.contains(screenPoint) else { return }
        let localPoint = CGPoint(
            x: screenPoint.x - screen.frame.origin.x,
            y: screenPoint.y - screen.frame.origin.y
        )
        let isRightClick = (event.type == .rightMouseDown)
        canvasView?.spawnRipple(at: localPoint, isSecondary: isRightClick)
    }
}

private final class ClickRippleView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func spawnRipple(at point: CGPoint, isSecondary: Bool) {
        guard let rootLayer = layer else { return }

        let initialRadius: CGFloat = 6
        let finalRadius: CGFloat = 28
        let color = isSecondary
            ? NSColor(red: 0.22, green: 0.66, blue: 1.0, alpha: 1.0)
            : NSColor(red: 1.0, green: 0.34, blue: 0.28, alpha: 1.0)

        let ring = CAShapeLayer()
        ring.frame = CGRect(
            x: point.x - finalRadius,
            y: point.y - finalRadius,
            width: finalRadius * 2,
            height: finalRadius * 2
        )
        let center = CGPoint(x: finalRadius, y: finalRadius)
        let startPath = CGPath(
            ellipseIn: CGRect(x: center.x - initialRadius, y: center.y - initialRadius, width: initialRadius * 2, height: initialRadius * 2),
            transform: nil
        )
        let endPath = CGPath(
            ellipseIn: CGRect(x: 0, y: 0, width: finalRadius * 2, height: finalRadius * 2),
            transform: nil
        )

        ring.path = endPath
        ring.fillColor = color.withAlphaComponent(0.24).cgColor
        ring.strokeColor = color.withAlphaComponent(0.95).cgColor
        ring.lineWidth = 3.0
        ring.opacity = 0

        rootLayer.addSublayer(ring)

        let pathAnim = CABasicAnimation(keyPath: "path")
        pathAnim.fromValue = startPath
        pathAnim.toValue = endPath

        let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
        opacityAnim.values = [0.95, 0.7, 0.0]
        opacityAnim.keyTimes = [0.0, 0.45, 1.0]

        let widthAnim = CABasicAnimation(keyPath: "lineWidth")
        widthAnim.fromValue = 3.5
        widthAnim.toValue = 1.0

        let group = CAAnimationGroup()
        group.animations = [pathAnim, opacityAnim, widthAnim]
        group.duration = 0.42
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = true

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            ring.removeFromSuperlayer()
        }
        ring.add(group, forKey: "clickRipple")
        CATransaction.commit()
    }
}
