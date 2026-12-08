import AppKit
import CryptoKit
import Observation
import WebKit

/// Renders each screen of a board once into a still image, kept on disk, so the board can zoom and move
/// by scaling pictures instead of laying web pages out again at every step of the gesture.
@Observable
@MainActor
final class ScreenSnapshots {
    static let shared = ScreenSnapshots()

    /// Images are rendered at this fraction of the screen's width, in points (twice that in pixels on a Retina display).
    static let renderScale: CGFloat = 0.5

    private(set) var images: [String: NSImage] = [:]

    @ObservationIgnored private var queue: [Request] = []
    @ObservationIgnored private var queued: Set<String> = []
    @ObservationIgnored private var isRendering = false
    @ObservationIgnored private lazy var renderer = PageRenderer()
    @ObservationIgnored private let folder: URL

    struct Request {
        let key: String
        let file: SessionFile
        let version: FileVersion
        let size: CGSize
    }

    private init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "com.tguillain.kobo/snapshots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static func key(for version: FileVersion, size: CGSize) -> String {
        let source = "\(version.url.path)|\(version.date?.timeIntervalSince1970 ?? 0)|\(Int(size.width))x\(Int(size.height))"
        return SHA256.hash(data: Data(source.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The image of this version of the screen if it is ready; otherwise asks for it and returns nil.
    func image(for file: SessionFile, version: FileVersion, size: CGSize) -> NSImage? {
        let key = Self.key(for: version, size: size)
        if let image = images[key] {
            return image
        }
        request(Request(key: key, file: file, version: version, size: size))
        return nil
    }

    private func request(_ request: Request) {
        guard !queued.contains(request.key) else {
            return
        }
        queued.insert(request.key)
        // Asked for later means seen more recently: render it first.
        queue.append(request)
        Task { await drain() }
    }

    private func drain() async {
        guard !isRendering else {
            return
        }
        isRendering = true
        defer { isRendering = false }
        while let request = queue.popLast() {
            let image = await load(request)
            images[request.key] = image
        }
    }

    private func load(_ request: Request) async -> NSImage {
        let cached = folder.appending(path: "\(request.key).png")
        if let image = NSImage(contentsOf: cached) {
            return image
        }
        let image: NSImage
        if request.file.kind == .image {
            image = NSImage(contentsOf: request.version.url).map { Self.downscaled($0, width: request.size.width * Self.renderScale) } ?? NSImage()
        } else {
            image = await renderer.render(request, width: request.size.width * Self.renderScale) ?? NSImage()
        }
        if let data = Self.png(image) {
            try? data.write(to: cached)
        }
        return image
    }

    private static func downscaled(_ image: NSImage, width: CGFloat) -> NSImage {
        guard image.size.width > width * 2 else {
            return image
        }
        let size = NSSize(width: width * 2, height: width * 2 * image.size.height / image.size.width)
        let result = NSImage(size: size)
        result.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        result.unlockFocus()
        return result
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// One hidden web view that loads a page at its real size and takes a picture of it.
@MainActor
private final class PageRenderer: NSObject, WKNavigationDelegate {
    private let window: NSWindow
    private let webView: WKWebView
    private var finished: CheckedContinuation<Void, Never>?
    private var generation = 0

    /// Leaves time for fonts, images and entry animations before the picture is taken.
    private static let settleDelay: Duration = .milliseconds(450)
    private static let timeout: Duration = .seconds(8)

    override init() {
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1440, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        super.init()
        webView.navigationDelegate = self
        window.contentView = webView
        window.orderBack(nil)
    }

    func render(_ request: ScreenSnapshots.Request, width: CGFloat) async -> NSImage? {
        let size = request.size
        window.setContentSize(size)
        webView.frame = NSRect(origin: .zero, size: size)

        let folder = request.file.url.deletingLastPathComponent()
        if request.version.isCurrent {
            webView.loadFileURL(request.version.url, allowingReadAccessTo: folder)
        } else if let data = try? Data(contentsOf: request.version.url) {
            let mime = switch request.file.url.pathExtension.lowercased() {
            case "svg": "image/svg+xml"
            case "pdf": "application/pdf"
            default: "text/html"
            }
            webView.load(data, mimeType: mime, characterEncodingName: "utf-8", baseURL: folder)
        } else {
            return nil
        }

        generation += 1
        let current = generation
        await withCheckedContinuation { continuation in
            finished = continuation
            Task { [weak self] in
                try? await Task.sleep(for: Self.timeout)
                guard self?.generation == current else {
                    return
                }
                self?.finish()
            }
        }
        try? await Task.sleep(for: Self.settleDelay)

        let configuration = WKSnapshotConfiguration()
        configuration.rect = NSRect(origin: .zero, size: size)
        configuration.snapshotWidth = NSNumber(value: Double(width))
        return try? await webView.takeSnapshot(configuration: configuration)
    }

    private func finish() {
        finished?.resume()
        finished = nil
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { finish() }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { finish() }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { finish() }
    }
}
