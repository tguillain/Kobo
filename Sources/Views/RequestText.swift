import AppKit
import Permissions
import SwiftUI

/// The text of a request, as tall as it is up to a point where it scrolls. AppKit draws it: a huge one is laid out as
/// it is scrolled through, where SwiftUI would freeze, and it knows when its last line is in view.
struct RequestText: NSViewRepresentable {
    struct Reading: Equatable {
        var overflows = false
        var isAtEnd = true
    }

    let details: [PermissionDetail]
    let isLarge: Bool
    let maximumHeight: CGFloat
    /// Scrolls to the end each time it goes up.
    let endCalls: Int
    let onReading: (Reading) -> Void

    private static let inset = NSSize(width: 14, height: 12)

    func makeCoordinator() -> Coordinator {
        Coordinator(text: Self.text(details), isLarge: isLarge, maximumHeight: maximumHeight)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.drawsBackground = false
        textView.textContainerInset = Self.inset
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.layoutManager?.allowsNonContiguousLayout = isLarge
        textView.textStorage?.setAttributedString(context.coordinator.text)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(Theme.selected)]
        textView.setAccessibilityLabel("Demande complète")

        let scrollView = RestingScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = textView
        context.coordinator.observe(scrollView, onReading: onReading)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard context.coordinator.endCalls != endCalls else {
            return
        }
        context.coordinator.endCalls = endCalls
        scrollView.documentView?.scrollToEndOfDocument(nil)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 2 * Self.inset.width else {
            return nil
        }
        return CGSize(width: width, height: min(context.coordinator.height(for: width), maximumHeight))
    }

    /// Labels in the interface's font and values in the monospaced one, so none can pass for the other.
    private static func text(_ details: [PermissionDetail]) -> NSAttributedString {
        func style(_ font: NSFont, _ color: Color, spacing: CGFloat) -> [NSAttributedString.Key: Any] {
            let lineHeight: CGFloat = 18
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.paragraphSpacingBefore = spacing
            // An exact line height leaves the extra room above the words: bring half of it under them.
            let shift = ((lineHeight - font.ascender + font.descender) / 2).rounded()
            return [.font: font, .foregroundColor: NSColor(color), .paragraphStyle: paragraph, .baselineOffset: shift]
        }
        let value = style(.monospacedSystemFont(ofSize: 13, weight: .regular), Theme.text, spacing: 0)
        let text = NSMutableAttributedString()
        for (index, detail) in details.enumerated() {
            if index > 0 {
                text.append(NSAttributedString(string: "\n", attributes: value))
            }
            let label = style(.systemFont(ofSize: 13, weight: detail.isHeading ? .semibold : .regular), Theme.secondaryText, spacing: index == 0 ? 0 : detail.isHeading ? 12 : 6)
            text.append(NSAttributedString(string: detail.prefix, attributes: label))
            text.append(NSAttributedString(string: detail.value, attributes: value))
        }
        return text
    }

    @MainActor
    final class Coordinator: NSObject {
        let text: NSAttributedString
        var endCalls = 0
        private let isLarge: Bool
        private let maximumHeight: CGFloat
        private var measured: (width: CGFloat, height: CGFloat)?
        private var onReading: ((Reading) -> Void)?
        private var reading = Reading()

        init(text: NSAttributedString, isLarge: Bool, maximumHeight: CGFloat) {
            self.text = text
            self.isLarge = isLarge
            self.maximumHeight = maximumHeight
        }

        /// The height of the whole text at a width; a huge one is only known to be too tall.
        func height(for width: CGFloat) -> CGFloat {
            if isLarge {
                return .greatestFiniteMagnitude
            }
            if let measured, measured.width == width {
                return measured.height
            }
            let storage = NSTextStorage(attributedString: text)
            let layoutManager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: width - 2 * RequestText.inset.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            let bottom = max(layoutManager.usedRect(for: container).maxY, layoutManager.extraLineFragmentRect.maxY)
            let height = bottom.rounded(.up) + 2 * RequestText.inset.height
            measured = (width, height)
            return height
        }

        func observe(_ scrollView: NSScrollView, onReading: @escaping (Reading) -> Void) {
            self.onReading = onReading
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(didMove), name: name, object: scrollView.contentView)
            }
        }

        @objc private func didMove(_ notification: Notification) {
            guard let clipView = notification.object as? NSClipView, clipView.bounds.width > 2 * RequestText.inset.width else {
                return
            }
            let overflows = height(for: clipView.bounds.width) > maximumHeight + 0.5
            let updated = Reading(overflows: overflows, isAtEnd: !overflows || showsLastLine(clipView))
            guard updated != reading else {
                return
            }
            reading = updated
            // Told after the layout under way, which it would otherwise start again.
            DispatchQueue.main.async { [weak self] in
                self?.onReading?(updated)
            }
        }

        private func showsLastLine(_ clipView: NSClipView) -> Bool {
            guard let textView = clipView.documentView as? NSTextView, let layoutManager = textView.layoutManager,
                  let container = textView.textContainer, layoutManager.numberOfGlyphs > 0 else {
                return true
            }
            // Asked of the glyphs: the height of a text laid out in pieces is only an estimate.
            let visible = clipView.bounds.offsetBy(dx: -textView.textContainerOrigin.x, dy: -textView.textContainerOrigin.y)
            let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
            guard NSMaxRange(glyphs) >= layoutManager.numberOfGlyphs else {
                return false
            }
            let last = NSRange(location: layoutManager.numberOfGlyphs - 1, length: 1)
            return layoutManager.boundingRect(forGlyphRange: last, in: container).maxY <= visible.maxY + 2
        }
    }
}

/// Opens on the margin above the text. During its first layouts, a text view may bring its first glyph to the top edge,
/// past that margin: this undoes it, until the text really scrolls.
private final class RestingScrollView: NSScrollView {
    private var isAtRest = true

    override func scrollWheel(with event: NSEvent) {
        isAtRest = false
        super.scrollWheel(with: event)
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        if isAtRest, clipView.bounds.origin.y != 0 {
            if clipView.bounds.origin.y <= (documentView as? NSTextView)?.textContainerInset.height ?? 0 {
                clipView.setBoundsOrigin(.zero)
            } else {
                isAtRest = false
            }
        }
        super.reflectScrolledClipView(clipView)
    }
}
