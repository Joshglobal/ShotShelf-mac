import AppKit
import ScreenCaptureKit

/// Area capture with "capture same area again": choose a rectangle once, then re-capture
/// exactly the same pixels on demand so a series of shots lines up.
@MainActor final class AreaCapture {
    static let defaultsKey = "lastCaptureArea"
    var onCaptured: ((URL) -> Bool)?
    var onMessage: ((String) -> Void)?
    /// Hides ShotShelf's own floating UI and returns a closure that restores it.
    var hideDuringCapture: (() -> (() -> Void))?
    private var overlays: [AreaOverlayWindow] = []
    private var capturing = false

    /// Global Cocoa coordinates (origin bottom-left of the primary display), in points.
    var lastArea: CGRect? {
        get {
            guard let text = UserDefaults.standard.string(forKey: Self.defaultsKey) else { return nil }
            let rect = NSRectFromString(text)
            return rect.width >= 4 && rect.height >= 4 ? rect : nil
        }
        set { UserDefaults.standard.set(newValue.map { NSStringFromRect($0) }, forKey: Self.defaultsKey) }
    }

    func chooseArea() {
        guard !capturing, overlays.isEmpty, hasPermission() else { return }
        let previous = lastArea
        let mouse = NSEvent.mouseLocation
        NSApp.activate(ignoringOtherApps: true)
        overlays = NSScreen.screens.map { screen in
            let window = AreaOverlayWindow(screen: screen, previous: previous)
            window.onFinish = { [weak self] rect in self?.finishSelection(rect) }
            if screen.frame.contains(mouse) { window.makeKeyAndOrderFront(nil) } else { window.orderFrontRegardless() }
            return window
        }
        NSCursor.crosshair.push()
    }

    /// Capture the display under the pointer without changing the saved repeat area.
    func captureFullScreen() {
        guard !capturing, overlays.isEmpty, hasPermission() else { return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.screens.first else { return }
        capture(screen.frame, fullScreen: true)
    }

    func repeatLastArea() {
        guard !capturing, overlays.isEmpty else { return }
        guard let rect = lastArea else { chooseArea(); return }
        guard hasPermission() else { return }
        capture(rect)
    }

    static func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func hasPermission() -> Bool {
        guard !CGPreflightScreenCaptureAccess() else { return true }
        // Register the permission request so ShotShelf appears in the system list.
        if CGRequestScreenCaptureAccess() { return true }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Allow ShotShelf to capture your screen"
        alert.informativeText = "Enable ShotShelf in Screen Recording settings, then quit and reopen it if macOS asks. Normal ⌘⇧4 captures use Apple’s screenshot tool and do not grant ShotShelf access."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn { Self.openPermissionSettings() }
        return false
    }

    private func finishSelection(_ rect: CGRect?) {
        NSCursor.pop()
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        guard let rect, rect.width >= 4, rect.height >= 4 else { return }
        let area = rect.integral
        capturing = true
        lastArea = area
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000) // let the overlay leave the screen
            self.capture(area)
        }
    }

    private func capture(_ rect: CGRect, fullScreen: Bool = false) {
        guard let primary = NSScreen.screens.first else { capturing = false; return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(rect) }) else {
            capturing = false
            onMessage?("The saved area is outside the current display layout. Choose a new area.")
            return
        }
        capturing = true
        // screencapture -R expects points with the origin at the top-left of the primary display.
        let top = primary.frame.maxY - rect.maxY
        let region = "\(Int(rect.minX)),\(Int(top)),\(Int(rect.width)),\(Int(rect.height))"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ShotShelf-capture-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            capturing = false
            onMessage?(error.localizedDescription)
            return
        }
        let name = fullScreen ? "Screen" : "Area"
        let url = directory.appendingPathComponent("\(name) \(formatter.string(from: Date())).png")
        let restore = hideDuringCapture?() ?? {}
        func finish(_ error: String? = nil) {
            restore()
            capturing = false
            if let error {
                try? FileManager.default.removeItem(at: directory)
                onMessage?(error)
            } else if onCaptured?(url) == true {
                try? FileManager.default.removeItem(at: directory)
            } else {
                onMessage?("Could not add the capture to the library. The image is preserved at \(url.path)")
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            if fullScreen, #available(macOS 14, *) {
                do {
                    let displays = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
                    let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                    guard let display = displays.first(where: { $0.displayID == number?.uint32Value }) else {
                        throw AppFailure(message: "The selected display is no longer connected.")
                    }
                    let filter = SCContentFilter(display: display, excludingWindows: [])
                    let config = SCStreamConfiguration()
                    config.width = Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded())
                    config.height = Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded())
                    config.showsCursor = false
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    _ = try AgentPNG.write(image, to: url)
                    finish()
                } catch { finish(error.localizedDescription) }
                return
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-t", "png", "-R", region, url.path]
            process.terminationHandler = { finished in
                let status = finished.terminationStatus
                Task { @MainActor in
                    finish(status == 0 ? nil : "Capture failed. Check ShotShelf’s Screen Recording permission.")
                }
            }
            do { try process.run() } catch { finish(error.localizedDescription) }
        }
    }
}

final class AreaOverlayWindow: NSWindow {
    var onFinish: ((CGRect?) -> Void)?
    override var canBecomeKey: Bool { true }

    convenience init(screen: NSScreen, previous: CGRect?) {
        self.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        setFrame(screen.frame, display: false)
        let origin = screen.frame.origin
        let view = AreaOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.scale = screen.backingScaleFactor
        if let previous, previous.intersects(screen.frame) {
            view.previous = previous.offsetBy(dx: -origin.x, dy: -origin.y)
        }
        view.finish = { [weak self, unowned view] local in
            guard let self else { return }
            if let local { self.onFinish?(local.offsetBy(dx: origin.x, dy: origin.y)) }
            else if view.reusePrevious, let previous { self.onFinish?(previous) }
            else { self.onFinish?(nil) }
        }
        contentView = view
        makeFirstResponder(view)
    }
}

final class AreaOverlayView: NSView {
    var previous: CGRect?
    var scale: CGFloat = 2
    var finish: ((CGRect?) -> Void)?
    /// Set when the user presses Return to reuse the remembered area (which may be on another screen).
    private(set) var reusePrevious = false
    private var start: CGPoint?
    private var current: CGRect?
    private var pointer: CGPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        start = clamped(convert(event.locationInWindow, from: nil))
        pointer = start
        current = nil
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = clamped(convert(event.locationInWindow, from: nil))
        pointer = p
        current = Self.selection(from: start, to: p)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        if let start {
            let end = clamped(convert(event.locationInWindow, from: nil))
            current = Self.selection(from: start, to: end)
            pointer = end
        }
        start = nil
        if let rect = current, rect.width >= 4, rect.height >= 4 { finish?(rect) }
        else { current = nil; needsDisplay = true }
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: finish?(nil)                                   // Esc
        case 36, 76: reusePrevious = true; finish?(nil)         // Return / Enter
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill(using: .copy)
        // Fully transparent pixels can pass clicks through a borderless window.
        // Keep a tiny alpha even inside the selection so every drag stays ours.
        if let rect = current {
            NSColor.black.withAlphaComponent(0.01).setFill()
            rect.fill(using: .copy)
            let path = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1
            NSColor.white.setStroke(); path.stroke()
        } else if start == nil, let previous {
            // Reference outline only: it never becomes the active selection.
            let path = NSBezierPath(rect: previous.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1
            path.setLineDash([6, 4], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.55).setStroke(); path.stroke()
        }
        if let pointer, start != nil || current != nil {
            let rect = current?.integral ?? .zero
            let size = "\(Int((rect.width * scale).rounded())) × \(Int((rect.height * scale).rounded())) px"
            badge(size, at: CGPoint(x: pointer.x + 16, y: pointer.y - 34))
        }
        let hint = previous == nil
            ? "Drag to choose an area  ·  Esc to cancel"
            : "Drag for a new area  ·  Return reuses the outlined area  ·  Esc to cancel"
        let hintSize = (hint as NSString).size(withAttributes: attributes)
        badge(hint, at: CGPoint(x: bounds.midX - hintSize.width / 2 - 10, y: bounds.maxY - 80))
    }

    static func selection(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }
    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
    }
    static func badgeFrame(at point: CGPoint, size: NSSize, bounds: NSRect) -> NSRect {
        let width = min(size.width, max(0, bounds.width - 16))
        let height = min(size.height, max(0, bounds.height - 16))
        return NSRect(x: min(max(point.x, bounds.minX + 8), bounds.maxX - width - 8),
                      y: min(max(point.y, bounds.minY + 8), bounds.maxY - height - 8), width: width, height: height)
    }

    private var attributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
    }
    private func badge(_ text: String, at point: CGPoint) {
        let size = (text as NSString).size(withAttributes: attributes)
        let box = Self.badgeFrame(at: point, size: NSSize(width: size.width + 20, height: size.height + 10), bounds: bounds)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + 10, y: box.minY + 5), withAttributes: attributes)
    }
}
