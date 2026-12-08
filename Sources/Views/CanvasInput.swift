import AppKit
import SwiftUI

/// Trackpad and mouse wheel input for a pannable, zoomable surface.
/// It watches the window's scroll and pinch events and handles those over its own frame,
/// so the surface keeps them even when the pointer is over a web page drawn on it.
struct CanvasInput: NSViewRepresentable {
    /// Two-finger scroll or mouse wheel, in points, without modifier.
    var onPan: (CGSize) -> Void
    /// A zoom factor and the point to keep under the pointer, in the view's top-left coordinates.
    var onZoom: (CGFloat, CGPoint) -> Void
    /// Off while something is drawn over the surface (a sheet), so its own scrolling keeps working.
    var isEnabled = true

    func makeNSView(context: Context) -> InputView {
        InputView()
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.onPan = onPan
        view.onZoom = onZoom
        view.isEnabled = isEnabled
    }

    static func dismantleNSView(_ view: InputView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class InputView: NSView {
        var onPan: ((CGSize) -> Void)?
        var onZoom: ((CGFloat, CGPoint) -> Void)?
        var isEnabled = true
        private var monitor: Any?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else {
                return
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                guard let self, let handled = self.handle(event), handled else {
                    return event
                }
                return nil
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> Bool? {
            guard isEnabled, event.window === window, !isHiddenOrHasHiddenAncestor else {
                return nil
            }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point) else {
                return nil
            }
            switch event.type {
            case .magnify:
                onZoom?(1 + event.magnification, point)
            case .scrollWheel:
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let lineScale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                let dx = event.scrollingDeltaX * lineScale
                let dy = event.scrollingDeltaY * lineScale
                if flags.contains(.command) || flags.contains(.control) {
                    onZoom?(exp(dy * 0.008), point)
                } else {
                    onPan?(CGSize(width: dx, height: dy))
                }
            default:
                return false
            }
            return true
        }
    }
}

/// The dot grid of a surface that moves and zooms with it.
struct SurfaceDots: View {
    let offset: CGSize
    let scale: CGFloat

    var body: some View {
        Canvas { context, size in
            var spacing = 22 * scale
            while spacing < 14 {
                spacing *= 2
            }
            let radius = min(1.3, max(0.7, 1.2 * sqrt(scale * 4)))
            let startX = offset.width.truncatingRemainder(dividingBy: spacing) - spacing
            let startY = offset.height.truncatingRemainder(dividingBy: spacing) - spacing
            var path = Path()
            var y = startY
            while y < size.height + spacing {
                var x = startX
                while x < size.width + spacing {
                    path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += spacing
                }
                y += spacing
            }
            context.fill(path, with: .color(Theme.dot))
        }
        .background(Theme.canvas)
    }
}
