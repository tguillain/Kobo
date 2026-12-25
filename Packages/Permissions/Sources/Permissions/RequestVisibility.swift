import CoreGraphics

/// Whether a request shown on a zoomed and scrolled surface can really be read there.
public enum RequestVisibility {
    /// Under this zoom, the commands are too small to be read.
    private static let smallestScale: CGFloat = 0.8

    /// `frame` is where the request is drawn on screen, `area` the part of the screen that nothing covers.
    public static func isReadable(_ frame: CGRect, within area: CGRect, scale: CGFloat) -> Bool {
        !frame.isEmpty && scale >= smallestScale && area.contains(frame)
    }
}
