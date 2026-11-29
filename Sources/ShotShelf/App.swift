import AppKit
import SwiftUI
import Carbon
import UniformTypeIdentifiers
import ScreenCaptureKit

@main struct ShotShelfMain {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--control" {
            exit(RecordingCLI.run(Array(CommandLine.arguments.dropFirst(2))))
        }
        if CommandLine.arguments.contains("--automation-test-host") {
            guard let path = ProcessInfo.processInfo.environment["SHOTSHELF_DATA_DIR"], path.contains("shotshelf-automation-test-") else { exit(2) }
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let root = URL(fileURLWithPath: path)
            let delegate = AppDelegate()
            delegate.store = ShotStore(root: root)
            let fixture = FixtureAgentCapture(root: root)
            let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                Task { @MainActor in
                    let enabled = FileManager.default.fileExists(atPath: root.appendingPathComponent("enable-fixture-agent").path)
                    delegate.configureAgentAccess(enabled, backend: fixture)
                }
            }
            withExtendedLifetime(timer) { app.run() }; return
        }
        if CommandLine.arguments.contains("--recording-test") {
            let application = NSApplication.shared
            Task { await RecordingTests.run(); exit(0) }
            application.run(); return
        }
        if CommandLine.arguments.contains("--shortcut-settings-test") {
            _ = NSApplication.shared
            SelfTests.runShortcutSettings(); return
        }
        if CommandLine.arguments.contains("--annotation-layout-test") {
            _ = NSApplication.shared
            SelfTests.runAnnotationLayout(); return
        }
        if CommandLine.arguments.contains("--swipe-layout-test") {
            _ = NSApplication.shared
            SelfTests.runSwipeLayout(); return
        }
        if CommandLine.arguments.contains("--watcher-timing") {
            let application = NSApplication.shared
            Task { await SelfTests.runWatcherTiming(); exit(0) }
            application.run(); return
        }
        if CommandLine.arguments.contains("--self-test") { SelfTests.run(); return }
        let app = NSApplication.shared
        // A Finder-launched build copy must not compete for shortcuts or the library.
        // Test hosts and CLI commands return above and remain independently runnable.
        if let identifier = Bundle.main.bundleIdentifier,
           let existing = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }) {
            existing.activate(options: [.activateIgnoringOtherApps])
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
final class TrayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

}
final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onDismiss: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onDismiss?() }
}

@MainActor enum ShelfMenuIcon {
    // Template artwork lets macOS provide contrast on any menu bar background.
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            for (rect, radius) in [
                (NSRect(x: 6, y: 15, width: 6, height: 2), CGFloat(1)),
                (NSRect(x: 1, y: 8, width: 16, height: 5), CGFloat(1.5)),
                (NSRect(x: 1, y: 1, width: 7, height: 5), CGFloat(1.5)),
                (NSRect(x: 10, y: 1, width: 7, height: 5), CGFloat(1.5))
            ] {
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "ShotShelf"
        return image
    }()
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    lazy var store = ShotStore(root: ProcessInfo.processInfo.environment["SHOTSHELF_DATA_DIR"].map { URL(fileURLWithPath: $0) })
    lazy var recorder = RecordingController(root: store.root)
    private var automation: RecordingAutomation?
    static let agentAccessKey = "allowLocalAgentAccess"

    func configureAgentAccess(_ enabled: Bool, backend: (any AgentCaptureBackend)? = nil) {
        if enabled {
            if automation == nil {
                automation = RecordingAutomation(recorder: recorder, root: store.root, store: store, backend: backend)
            }
        } else {
            automation?.shutdown()
            automation = nil
        }
    }
    let imageWindows = ImageWindows()
    var recordingWindow: NSWindow?
    var recordingMenuItem: NSMenuItem?
    private var quittingAfterRecording = false
    let watcher = ScreenshotWatcher()
    var statusItem: NSStatusItem!
    var library: NSWindow?
    var settings: NSWindow?
    var shelf: NSPanel?
    let tray = TrayState()
    private var hoverReveal: DispatchWorkItem?
    private var hoverRevealAllowed = true
    var hotKey: EventHotKeyRef?
    let captureShortcuts = CaptureShortcuts()
    lazy var areaCapture: AreaCapture = {
        let capture = AreaCapture()
        capture.onCaptured = { [weak self] url in
            guard let self else { return false }
            let before = self.store.shots.count
            guard self.store.ingest(url) != nil else { return false }
            if self.store.shots.count == before { self.store.status = "Same as an earlier capture, so nothing new was saved." }
            return true
        }
        capture.onMessage = { [weak self] message in
            self?.showLibrary()
            self?.store.error = message
        }
        capture.hideDuringCapture = { [weak self] in
            guard let self else { return {} }
            let windows = ([self.library].compactMap { $0 } + self.imageWindows.visibleReferences).filter { $0.isVisible }
            let trayWasVisible = self.shelf?.isVisible == true
            windows.forEach { $0.orderOut(nil) }
            self.shelf?.orderOut(nil)
            return { [weak self] in
                windows.forEach { $0.orderFront(nil) }
                if trayWasVisible { self?.presentTray() }
            }
        }
        return capture
    }()
    var eventHandler: EventHandlerRef?
    var screenshotFolder: URL {
        let chosen = UserDefaults.standard.string(forKey: "watchFolder")
        let native = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        return URL(fileURLWithPath: ((chosen?.isEmpty == false ? chosen : native) ?? "~/Desktop").expandingTilde)
    }
    private var shareCleanup: Timer?
    func applicationDidFinishLaunching(_ notification: Notification) {
        ShotStore.sweepExpiredShares()
        shareCleanup = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in ShotStore.sweepExpiredShares() }
        }
        UserDefaults.standard.register(defaults: ["showPreview": true, "floatingEnabled": true])
        let menu = NSMenu()
        let main = NSMenuItem(); menu.addItem(main)
        let appMenu = NSMenu(); appMenu.addItem(withTitle: "Quit ShotShelf", action: #selector(quit), keyEquivalent: "q").target = self; main.submenu = appMenu
        let editItem = NSMenuItem(); menu.addItem(editItem); let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        for (title, action, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] { edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key) }
        let shelfItem = appMenu.insertItem(withTitle: "Recent screenshots", action: #selector(toggleShelf), keyEquivalent: "2", at: 0)
        shelfItem.target = self; shelfItem.keyEquivalentModifierMask = [.command, .shift]
        for (title, action) in [("Capture entire screen", #selector(captureFullScreen)), ("Capture area…", #selector(chooseArea)), ("Capture same area again", #selector(repeatArea))] {
            appMenu.insertItem(withTitle: title, action: action, keyEquivalent: "", at: appMenu.numberOfItems - 1).target = self
        }
        NSApp.mainMenu = menu
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = ShelfMenuIcon.image
        let statusMenu = NSMenu()
        for menu in [edit, statusMenu] {
            menu.addItem(withTitle: "Undo Move to Trash", action: #selector(undoTrash), keyEquivalent: "").target = self
        }
        for (title, action) in [("Recent screenshots  ⌘⇧2", #selector(toggleShelf)), ("Open library…", #selector(showLibrary)), ("Import images…", #selector(importImages)), ("Settings…", #selector(showSettings)), ("Quit ShotShelf", #selector(quit))] {
            statusMenu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        recordingMenuItem = statusMenu.insertItem(withTitle: "Record area…", action: #selector(toggleRecording), keyEquivalent: "", at: 0)
        recordingMenuItem?.target = self
        statusMenu.insertItem(withTitle: "Recordings…", action: #selector(showRecordings), keyEquivalent: "", at: 1).target = self
        if #available(macOS 15.0, *) {
            statusMenu.insertItem(withTitle: "Record window…", action: #selector(showWindowRecording), keyEquivalent: "", at: 1).target = self
        }
        recorder.onChange = { [weak self] in
            guard let self else { return }
            self.recordingMenuItem?.title = self.recorder.phase == .capturing ? "Stop recording" : (self.recorder.busy ? "Finishing recording…" : "Record area…")
            self.statusItem.button?.image = self.recorder.busy
                ? NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "ShotShelf recording")
                : ShelfMenuIcon.image
            self.statusItem.button?.contentTintColor = self.recorder.busy ? .systemRed : nil
        }
        recorder.onFinished = { [weak self] in
            guard let self else { return }
            if self.quittingAfterRecording { NSApp.reply(toApplicationShouldTerminate: true) }
            else { self.showRecordings() }
        }
        let unlock = statusMenu.addItem(withTitle: "Unlock floating references", action: #selector(unlockReferences), keyEquivalent: "")
        unlock.target = self
        unlock.isHidden = true
        imageWindows.lockChanged = { locked in unlock.isHidden = !locked }
        statusMenu.insertItem(NSMenuItem.separator(), at: 0)
        let repeatItem = statusMenu.insertItem(withTitle: "", action: #selector(repeatArea), keyEquivalent: "", at: 0)
        repeatItem.target = self
        let areaItem = statusMenu.insertItem(withTitle: "", action: #selector(chooseArea), keyEquivalent: "", at: 0)
        areaItem.target = self
        let screenItem = statusMenu.insertItem(withTitle: "", action: #selector(captureFullScreen), keyEquivalent: "", at: 0)
        screenItem.target = self
        captureShortcuts.onChange = { [weak self, weak areaItem, weak repeatItem, weak screenItem] in
            guard let self else { return }
            screenItem?.title = "Capture entire screen  " + self.captureShortcuts.fullScreen.label
            areaItem?.title = "Capture area…  " + self.captureShortcuts.area.label
            repeatItem?.title = "Capture same area again  " + self.captureShortcuts.repeatArea.label
        }
        captureShortcuts.onChange?()
        statusItem.menu = statusMenu
        store.onImport = { [weak self] shot in self?.showPreview(shot) }
        if ProcessInfo.processInfo.environment["SHOTSHELF_NO_WATCH"] != "1" { watcher.start(folder: screenshotFolder, store: store) }
        for shot in store.shots where !shot.ocrComplete { store.recognize(shot.id) }
        configureAgentAccess(UserDefaults.standard.bool(forKey: Self.agentAccessKey))
        installHotKey()
        showLibrary()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { store.save() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard imageWindows.approveQuit() else { return .terminateCancel }
        guard recorder.busy else { return .terminateNow }
        quittingAfterRecording = true
        if recorder.phase == .capturing { recorder.stop() }
        recorder.message = "Finishing your recording before quitting…"
        showRecordings(); return .terminateLater
    }
    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(undoTrash) || store.canUndoTrash
    }

    @objc func undoTrash() {
        store.undoTrash()
        if store.error != nil { showLibrary() }
        if shelf?.isVisible == true { presentTray() }
    }

    @objc func quit() { NSApp.terminate(nil) }
    @objc func toggleRecording() {
        if recorder.phase == .capturing { recorder.stop(); return }
        guard !recorder.busy else { showRecordings(); return }
        shelf?.orderOut(nil); library?.orderOut(nil); recordingWindow?.orderOut(nil); settings?.orderOut(nil)
        recorder.start()
    }
    @objc func showWindowRecording() {
        showRecordings()
        if !recorder.busy { recorder.choosingWindow = true }
    }
    func recordWindow(_ window: SCWindow) {
        guard !recorder.busy else { return }
        recorder.choosingWindow = false
        shelf?.orderOut(nil); library?.orderOut(nil); recordingWindow?.orderOut(nil); settings?.orderOut(nil)
        if #available(macOS 15.0, *) { recorder.startWindow(window) }
    }
    @objc func showRecordings() {
        if recordingWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 440), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "ShotShelf Recordings"; window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: RecordingsView(recorder: recorder, start: { [weak self] in self?.toggleRecording() }, startWindow: { [weak self] in self?.recordWindow($0) }))
            window.center(); recordingWindow = window
        }
        recorder.refresh()
        NSApp.activate(ignoringOtherApps: true); recordingWindow?.makeKeyAndOrderFront(nil)
    }
    @objc func showLibrary() {
        if library == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "ShotShelf"; window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: LibraryView(store: store, app: self))
            window.center(); library = window
        }
        NSApp.activate(ignoringOtherApps: true); library?.makeKeyAndOrderFront(nil)
    }
    @objc func unlockReferences() { imageWindows.unlock() }
    @objc func showSettings() {
        if settings == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Settings"; window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ScrollView { SettingsView(app: self) }.frame(width: 526, height: 680)); window.center(); settings = window
        }
        NSApp.activate(ignoringOtherApps: true); settings?.makeKeyAndOrderFront(nil)
    }
    @objc func toggleShelf() {
        if shelf?.isVisible == true && !tray.collapsed { hideShelf() }
        else { tray.collapsed = false; presentTray(); shelf?.makeKeyAndOrderFront(nil) }
    }
    func hideShelf() {
        hoverReveal?.cancel(); hoverReveal = nil
        tray.collapsed = true
        tray.latest()
        presentTray()
        // Collapsing underneath the cursor must not immediately reopen the tray.
        hoverRevealAllowed = !(shelf?.frame.contains(NSEvent.mouseLocation) ?? false)
    }
    func hoverCollapsedTray(_ inside: Bool) {
        hoverReveal?.cancel(); hoverReveal = nil
        guard inside else { hoverRevealAllowed = true; return }
        guard tray.collapsed, hoverRevealAllowed else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.tray.collapsed, self.shelf?.isVisible == true,
                  self.shelf?.frame.contains(NSEvent.mouseLocation) == true else { return }
            self.tray.collapsed = false
            self.presentTray() // Reveal without activating or stealing keyboard focus.
        }
        hoverReveal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }
    func showPreview(_ shot: Shot) {
        guard UserDefaults.standard.bool(forKey: "showPreview") else { return }
        presentTray()
    }
    func presentTray() {
        if shelf == nil {
            let panel = ShelfPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.onDismiss = { [weak self] in self?.hideShelf() }
            panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let hosting = TrayHostingView(rootView: ShelfView(store: store, tray: tray, app: self))
            hosting.sizingOptions = []
            panel.contentView = hosting
            shelf = panel
        }
        guard let panel = shelf else { return }
        let point = NSEvent.mouseLocation
        let screen = panel.isVisible ? panel.screen : (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)
        guard let frame = screen?.visibleFrame else { return }
        let shots = tray.displayed(store.shots)
        let film = UserDefaults.standard.string(forKey: "trayArrangement") == TrayArrangement.filmstrip.rawValue
        let cardHeight: CGFloat
        if shots.isEmpty { cardHeight = 50 }
        else if film { cardHeight = shots.count > 1 ? 245 : TrayLayout.imageSize(store.imageURL(shots[0])).height }
        else {
            let rows = PackedTrayRow.make(shots.map { TrayLayout.imageSize(store.imageURL($0)) })
            cardHeight = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * 6 + 12
        }
        let showsHandle = UserDefaults.standard.string(forKey: "trayHandleStyle") != TrayHandleStyle.none.rawValue
        let height: CGFloat = tray.collapsed ? 36 : TraySizing.height(content: cardHeight + (showsHandle ? 38 : 9), available: frame.height - 36, fraction: UserDefaults.standard.object(forKey: "trayHeightFraction") as? Double ?? 0.8)
        let width: CGFloat = tray.collapsed ? 78 : 266
        panel.setFrame(NSRect(x: frame.maxX - width - 18, y: frame.minY + 18, width: width, height: height), display: true)
        panel.invalidateShadow()
        DispatchQueue.main.async { panel.invalidateShadow() }
        panel.orderFrontRegardless()
    }
    func resizeTray(to height: CGFloat) {
        guard let screen = shelf?.screen else { return }
        let available = max(1, screen.visibleFrame.height - 36)
        UserDefaults.standard.set(min(1, max(0.25, height / available)), forKey: "trayHeightFraction")
        presentTray()
    }
    @objc func importImages() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff]; panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        if panel.runModal() == .OK { for url in panel.urls { if let id = store.ingest(url, announce: false), let folder = store.selectedCollection { store.addToCollection(folder, ids: [id]) } }; showLibrary() }
    }
    func chooseFolder() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.directoryURL = screenshotFolder
        if panel.runModal() == .OK, let url = panel.url { UserDefaults.standard.set(url.path, forKey: "watchFolder"); watcher.start(folder: url, store: store) }
    }
    func exportImage(_ shot: Shot) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = shot.originalName
        if panel.runModal() == .OK, let url = panel.url {
            do { try Data(contentsOf: store.imageURL(shot)).write(to: url, options: .atomic) } catch { store.error = error.localizedDescription }
        }
    }
    func exportCollage(_ shots: [Shot]) {
        guard !shots.isEmpty else { return }
        guard shots.count <= 40 else { store.error = "Choose up to 40 screenshots per collage."; return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.png]; panel.nameFieldStringValue = "ShotShelf collage.png"
        if panel.runModal() == .OK, let url = panel.url {
            let urls = shots.map { store.imageURL($0) }
            store.status = "Exporting collage…"
            Task {
                do {
                    let data = try await Task.detached(priority: .userInitiated) { try Collage.render(urls) }.value
                    try data.write(to: url, options: .atomic); store.status = "Collage exported"
                } catch { store.error = error.localizedDescription }
            }
        }
    }
    @objc func captureFullScreen() { areaCapture.captureFullScreen() }
    @objc func chooseArea() { areaCapture.chooseArea() }
    @objc func repeatArea() { areaCapture.repeatLastArea() }
    func handleHotKey(_ id: UInt32) {
        switch id {
        case 2: chooseArea()
        case 3: repeatArea()
        case 4: captureFullScreen()
        default: toggleShelf()
        }
    }
    func installHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            let id = hotKeyID.id
            MainActor.assumeIsolated { delegate.handleHotKey(id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        let result = RegisterEventHotKey(UInt32(kVK_ANSI_2), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x53484C46, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        if result != noErr { store.status = "⌘⇧2 is in use. Open the shelf from the menu bar." }
        captureShortcuts.install()
    }
}
private extension String { var expandingTilde: String { (self as NSString).expandingTildeInPath } }

enum Collage {
    static func render(_ urls: [URL]) throws -> Data {
        guard !urls.isEmpty, urls.count <= 40 else { throw AppFailure(message: "Choose 1–40 images.") }
        let columns = urls.count == 1 ? 1 : (urls.count <= 6 ? 2 : 3)
        let rows = (urls.count + columns - 1) / columns
        let cell = 560, gap = 24
        let width = columns * cell + (columns + 1) * gap, height = rows * cell + (rows + 1) * gap
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw AppFailure(message: "Could not create collage.") }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (i, url) in urls.enumerated() {
            guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { throw AppFailure(message: "A selected image is missing or unreadable.") }
            let scale = min(CGFloat(cell) / image.size.width, CGFloat(cell) / image.size.height)
            let w = image.size.width * scale, h = image.size.height * scale
            let x = CGFloat(gap + (i % columns) * (cell + gap)) + (CGFloat(cell) - w) / 2
            let y = CGFloat(height - gap - (i / columns + 1) * cell - (i / columns) * gap) + (CGFloat(cell) - h) / 2
            image.draw(in: NSRect(x: x, y: y, width: w, height: h))
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw AppFailure(message: "Could not encode collage.") }
        return png
    }
}
