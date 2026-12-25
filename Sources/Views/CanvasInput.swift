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
            var spacing = 24 * scale
            while spacing < 14 {
                spacing *= 2
            }
            let radius = min(1.1, max(0.7, 1.1 * sqrt(scale)))
            let startX = offset.width.truncatingRemainder(dividingBy: spacing) - spacing / 2
            let startY = offset.height.truncatingRemainder(dividingBy: spacing) - spacing / 2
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

/// Keeps a pannable surface from losing its content: however far one moves, part of the content stays in view.
enum SurfaceLimits {
    /// How much of the content, at least, stays on screen, in points.
    private static let maximumMargin: CGFloat = 360

    /// The nearest offset where `content` (in surface coordinates, drawn at `scale` and moved by the offset) still reaches into the view.
    static func clamp(_ offset: CGSize, content: CGRect, scale: CGFloat, viewport: CGSize) -> CGSize {
        guard !content.isNull, content.width > 0, viewport.width > 0, viewport.height > 0 else {
            return offset
        }
        let margin = min(maximumMargin, min(viewport.width, viewport.height) * 0.45)
        return CGSize(
            width: clamp(offset.width, low: margin - content.maxX * scale, high: viewport.width - margin - content.minX * scale),
            height: clamp(offset.height, low: margin - content.maxY * scale, high: viewport.height - margin - content.minY * scale)
        )
    }

    private static func clamp(_ value: CGFloat, low: CGFloat, high: CGFloat) -> CGFloat {
        guard low <= high else {
            return (low + high) / 2
        }
        return min(max(value, low), high)
    }
}
