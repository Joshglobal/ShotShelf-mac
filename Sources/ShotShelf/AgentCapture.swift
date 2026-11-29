import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

struct AgentWindow: Codable, Equatable {
    let id: UInt32
    let bundleID: String
    let pid: Int32
    let launched: Double
    let title: String
    let width: Double
    let height: Double
    var json: [String: Any] { ["id": id, "bundleID": bundleID, "title": title] }
    @MainActor init(_ w: SCWindow) {
        id = w.windowID; bundleID = w.owningApplication?.bundleIdentifier ?? ""
        pid = w.owningApplication?.processID ?? 0
        launched = NSRunningApplication(processIdentifier: pid)?.launchDate?.timeIntervalSince1970 ?? 0
        title = w.title ?? ""; width = w.frame.width; height = w.frame.height
    }
    init(id: UInt32, bundleID: String, title: String, width: Double = 640, height: Double = 360) {
        self.id = id; self.bundleID = bundleID; self.title = title; self.width = width; self.height = height
        pid = 123; launched = 1
    }
}
@MainActor protocol AgentCaptureBackend {
    var permission: Bool { get }
    func windows() async throws -> [AgentWindow]
    func image(_ target: AgentWindow) async throws -> CGImage
}
@MainActor final class NativeAgentCapture: AgentCaptureBackend {
    var permission: Bool { CGPreflightScreenCaptureAccess() }
    func nativeWindows() async throws -> [SCWindow] {
        guard permission else { throw AgentFailure("SCREEN_PERMISSION_MISSING", "ShotShelf lacks macOS Screen Recording permission.", "Enable ShotShelf in System Settings → Privacy & Security → Screen Recording; reopen it if macOS requests it.", 4) }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows.filter { $0.windowLayer == 0 && $0.frame.width > 60 && $0.frame.height > 60 && $0.owningApplication != nil && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier }
    }
    func windows() async throws -> [AgentWindow] { try await nativeWindows().map(AgentWindow.init) }
    func resolve(_ target: AgentWindow) async throws -> SCWindow {
        guard let window = try await nativeWindows().first(where: { $0.windowID == target.id }) else { throw AgentFailure("STALE_TARGET", "The selected window is no longer available.", "Run scoped discovery again.", 5) }
        guard AgentWindow(window) == target else { throw AgentFailure("TARGET_CHANGED", "The window identity, title or dimensions changed after discovery.", "Run scoped discovery and explicitly select the target again.", 5) }
        return window
    }
    func image(_ target: AgentWindow) async throws -> CGImage {
        guard #available(macOS 14.0, *) else { throw AgentFailure("UNSUPPORTED", "Direct window capture requires macOS 14 or newer.", "Use a supported Mac; no display fallback is performed.", 5) }
        let window = try await resolve(target)
        try Task.checkCancellation()
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
        config.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        _ = try await resolve(target)
        return image
    }
}
enum AgentPNG {
    static func write(_ image: CGImage, to output: URL) throws -> [String: Any] {
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw AppFailure(message: "Cannot create PNG encoder.") }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw AppFailure(message: "PNG encoding failed.") }
        try (data as Data).write(to: output, options: .atomic)
        guard let source = CGImageSourceCreateWithURL(output as CFURL, nil), let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil), decoded.width == image.width, decoded.height == image.height else {
            try? FileManager.default.removeItem(at: output)
            throw AppFailure(message: "Written PNG could not be decoded.")
        }
        return ["path": output.path, "width": decoded.width, "height": decoded.height, "fileSize": data.length]
    }
}
// Deterministic fixture backend is only constructed by the isolated test host.
@MainActor final class FixtureAgentCapture: AgentCaptureBackend {
    let root: URL
    init(root: URL) { self.root = root }
    var permission: Bool { !FileManager.default.fileExists(atPath: root.appendingPathComponent("deny-screen").path) }
    func windows() async throws -> [AgentWindow] {
        guard permission else { throw AgentFailure("SCREEN_PERMISSION_MISSING", "Synthetic permission denied.", "Enable Screen Recording for the real app.", 4) }
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("stale-window").path) { return [] }
        let title = FileManager.default.fileExists(atPath: root.appendingPathComponent("changed-window").path) ? "Changed" : "Workshop synthetic preview"
        return [AgentWindow(id: 42, bundleID: "test.shotshelf.fixture", title: title), AgentWindow(id: 43, bundleID: "test.shotshelf.fixture", title: "Other synthetic preview"), AgentWindow(id: 99, bundleID: "test.private", title: "UNRELATED_PRIVATE_TITLE")]
    }
    func image(_ target: AgentWindow) async throws -> CGImage {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 720, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1280, height: 720).fill()
        NSColor.systemBlue.setFill(); NSRect(x: 80, y: 80, width: 1120, height: 560).fill()
        ("ShotShelf · Synthetic preview\n1280 × 720 · Retina 2×\nWindow 42 — local PNG" as NSString).draw(in: NSRect(x: 130, y: 250, width: 1000, height: 250), withAttributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.white])
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.cgImage!
    }
}
