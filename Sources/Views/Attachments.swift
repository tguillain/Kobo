import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A picture sent to Claude with a message, ready for the API: PNG or JPEG, small enough to go through.
struct MessageImage: Sendable, Hashable {
    let data: Data
    let mediaType: String

    /// The longest side Claude looks at; bigger pictures only cost more.
    private static let maxSide: CGFloat = 1800
    /// The API refuses pictures over 5 MB once encoded.
    private static let maxBytes = 3_500_000

    init?(image: NSImage) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let scale = min(1, Self.maxSide / max(width, height))
        let size = NSSize(width: (width * scale).rounded(), height: (height * scale).rounded())
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
            .draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        if let png = bitmap.representation(using: .png, properties: [:]), png.count <= Self.maxBytes {
            data = png
            mediaType = "image/png"
        } else if let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8]), jpeg.count <= Self.maxBytes {
            data = jpeg
            mediaType = "image/jpeg"
        } else {
            return nil
        }
    }
}

/// Something joined to the message being written: a picture Claude will see, or a file it can open by its path.
struct Attachment: Identifiable, Hashable {
    enum Content: Hashable {
        case image(MessageImage)
        case file(URL)
    }

    let id = UUID()
    let content: Content
    let name: String
    let thumbnail: NSImage?

    static func image(_ image: NSImage, name: String) -> Attachment? {
        MessageImage(image: image).map { Attachment(content: .image($0), name: name, thumbnail: image) }
    }

    /// A file from Finder: pictures are sent as pictures, anything else by its path.
    static func file(_ url: URL) -> Attachment? {
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        if let type, type.conforms(to: .image), !type.conforms(to: .svg), let image = NSImage(contentsOf: url) {
            return Self.image(image, name: url.lastPathComponent)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return Attachment(content: .file(url), name: url.lastPathComponent, thumbnail: NSWorkspace.shared.icon(forFile: url.path))
    }

    /// The pictures or files on the pasteboard, nil when it only holds text (then ⌘V pastes as usual).
    static func fromPasteboard(_ pasteboard: NSPasteboard = .general) -> [Attachment]? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.compactMap(file)
        }
        guard pasteboard.string(forType: .string) == nil,
              let images = pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage], !images.isEmpty else {
            return nil
        }
        return images.enumerated().compactMap { index, image in
            Self.image(image, name: images.count == 1 ? "Image collée" : "Image collée \(index + 1)")
        }
    }
}

extension [Attachment] {
    var images: [MessageImage] {
        compactMap { if case .image(let image) = $0.content { image } else { nil } }
    }

    /// The message with the joined files' paths added, so Claude can open them.
    func text(adding message: String) -> String {
        let files = compactMap { if case .file(let url) = $0.content { url.path } else { nil } }
        guard !files.isEmpty else {
            return message
        }
        let list = files.map { "- \($0)" }.joined(separator: "\n")
        let intro = files.count == 1 ? "Fichier joint :" : "Fichiers joints :"
        return [message.trimmingCharacters(in: .whitespacesAndNewlines), "\(intro)\n\(list)"]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

/// The joined pictures and files above the text being written, each with a button to take it off.
struct AttachmentStrip: View {
    @Binding var attachments: [Attachment]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    ZStack(alignment: .topTrailing) {
                        preview(attachment)
                        Button {
                            withAnimation(.snappy) {
                                attachments.removeAll { $0.id == attachment.id }
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 5, y: -5)
                        .accessibilityLabel("Retirer \(attachment.name)")
                        .help("Retirer \(attachment.name)")
                    }
                }
            }
            .padding(.top, 6)
            .padding(.trailing, 6)
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder
    private func preview(_ attachment: Attachment) -> some View {
        switch attachment.content {
        case .image:
            if let thumbnail = attachment.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 64)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                    .help(attachment.name)
            }
        case .file:
            HStack(spacing: 6) {
                if let thumbnail = attachment.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .frame(width: 22, height: 22)
                }
                Text(attachment.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(Theme.control, in: .rect(cornerRadius: 10, style: .continuous))
        }
    }
}

/// Catches ⌘V while the composer has focus when the pasteboard holds pictures or files rather than text.
struct PasteAttachmentsMonitor: NSViewRepresentable {
    let isActive: Bool
    let onPaste: ([Attachment]) -> Void

    final class Coordinator {
        var monitor: Any?
        var isActive = false
        var onPaste: ([Attachment]) -> Void = { _ in }
        weak var view: NSView?

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak coordinator] event in
            guard let coordinator, coordinator.isActive,
                  event.window != nil, event.window === coordinator.view?.window,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v",
                  let attachments = Attachment.fromPasteboard(), !attachments.isEmpty else {
                return event
            }
            coordinator.onPaste(attachments)
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.onPaste = onPaste
    }
}
