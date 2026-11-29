import AppKit
import SwiftUI
import CoreImage

@MainActor enum SelfTests {
    static func runShortcutSettings() {
        let expected = CGRect(x: 20, y: 30, width: 300, height: 200)
        require(AreaOverlayView.selection(from: CGPoint(x: 320, y: 230), to: CGPoint(x: 20, y: 30)) == expected, "area drag normalizes reverse direction")
        require(AreaOverlayView.selection(from: CGPoint(x: 20, y: 230), to: CGPoint(x: 320, y: 30)) == expected, "area drag normalizes diagonal direction")
        let screen = NSRect(x: 0, y: 0, width: 800, height: 600)
        for corner in [CGPoint(x: -50, y: -50), CGPoint(x: 850, y: 650)] {
            require(screen.contains(AreaOverlayView.badgeFrame(at: corner, size: NSSize(width: 140, height: 30), bounds: screen)), "dimension badge stays on screen")
        }
        let suite = "ShotShelf-shortcut-tests-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let shortcuts = CaptureShortcuts(preferences: prefs)
        require(shortcuts.area.label == "⌃⇧4" && shortcuts.repeatArea.label == "⌃⇧5", "simpler capture shortcut defaults")
        shortcuts.set(shortcuts.area, action: .repeatArea)
        require(shortcuts.repeatArea.label == "⌃⇧5" && shortcuts.message != nil, "duplicate shortcut preserves previous choice")
        require(shortcuts.fullScreen.label == "⌃⇧3", "full screen shortcut default")
        shortcuts.set(shortcuts.area, action: .fullScreen)
        require(shortcuts.fullScreen.label == "⌃⇧3" && shortcuts.message != nil, "full screen rejects duplicate area shortcut")
        shortcuts.set(shortcuts.fullScreen, action: .repeatArea)
        require(shortcuts.repeatArea.label == "⌃⇧5" && shortcuts.message != nil, "repeat rejects duplicate full screen shortcut")
        let reserved = CaptureShortcut(digit: 4, modifiers: CaptureShortcut.modifierOptions.first { $0.0 == "⌘⇧" }!.1)
        shortcuts.set(reserved, action: .area)
        require(shortcuts.area.label == "⌃⇧4" && shortcuts.message != nil, "native screenshot shortcut stays reserved")
        let custom = CaptureShortcut(digit: 8, modifiers: CaptureShortcut.modifierOptions[0].1)
        prefs.set(try! JSONEncoder().encode(custom), forKey: "captureAreaShortcut")
        require(CaptureShortcuts(preferences: prefs).area == custom, "saved shortcut reloads")
        prefs.set(try! JSONEncoder().encode(CaptureShortcut(digit: 99, modifiers: 0)), forKey: "captureAreaShortcut")
        require(CaptureShortcuts(preferences: prefs).area.label == "⌃⇧4", "invalid stored shortcut falls back safely")
        prefs.set(try! JSONEncoder().encode(custom), forKey: "fullScreenShortcut")
        require(CaptureShortcuts(preferences: prefs).fullScreen == custom, "full screen custom shortcut reloads")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CaptureShortcutSettings(shortcuts: shortcuts))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        require(host.fittingSize.height > 0, "shortcut settings render")
        window.close()
    }
    static func runAnnotationLayout() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shotshelf-annotation-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ShotStore(root: root)
        let model = AnnotationModel(image: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 480)))
        let window = AnnotationWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnnotationEditor(model: model, store: store, name: "Synthetic.png"))
        window.contentView = host
        for tool in MarkStyle.allCases {
            model.choose(tool)
            for width in [820.0, 550.0] {
                window.setContentSize(NSSize(width: width, height: 560))
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                require(host.fittingSize.width.isFinite, "annotation layout: \(tool.rawValue) at \(Int(width))px")
            }
        }
        window.close()
    }
    static func runSwipeLayout() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 250, height: 180), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ScrollView {
            Color.gray.frame(width: 242, height: 120)
                .background(TraySwipeCapture(progress: { _ in }, commit: { _ in }))
        })
        panel.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 250, height: 180)
        host.layoutSubtreeIfNeeded()
        func sensors(_ view: NSView) -> [TraySwipeSensor] {
            (view as? TraySwipeSensor).map { [$0] } ?? view.subviews.flatMap(sensors)
        }
        let views = sensors(host)
        require(views.count == 1, "swipe sensor exists in hosted preview")
        let sensor = views[0]
        print("Sensor frame: \(sensor.frame), visible: \(sensor.visibleRect), attached: \(sensor.window != nil)")
        require(sensor.bounds.width > 200 && sensor.bounds.height > 100, "swipe sensor covers preview")
        var actions: [TraySwipeAction] = []
        sensor.commit = { actions.append($0) }
        let inside = NSPoint(x: 120, y: 60)
        require(!sensor.receive(dx: -90, dy: 0, phase: .changed, momentum: [], point: NSPoint(x: 120, y: -20)), "outside image cannot claim swipe")
        require(sensor.receive(dx: -90, dy: 0, phase: .changed, momentum: [], point: inside), "movement without began reaches detector")
        _ = sensor.receive(dx: 0, dy: 0, phase: .ended, momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        require(actions == [.archive], "phase-less start commits archive exactly once")
        _ = sensor.receive(dx: -100, dy: 0, phase: [], momentum: .changed, point: inside)
        _ = sensor.receive(dx: 0, dy: 0, phase: [], momentum: .ended, point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        require(actions == [.archive], "momentum cannot repeat archive")
        _ = sensor.receive(dx: 90, dy: 0, phase: [], momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        require(actions == [.archive, .trash], "unphased scroll commits once after idle")
        _ = sensor.receive(dx: 1, dy: 30, phase: .began, momentum: [], point: inside)
        _ = sensor.receive(dx: 120, dy: 0, phase: .changed, momentum: [], point: inside)
        _ = sensor.receive(dx: 0, dy: 0, phase: .ended, momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        require(actions.count == 2, "vertical native gesture never trashes")
        _ = sensor.receive(dx: 0, dy: -120, phase: .began, momentum: [], point: inside)
        require(!sensor.receive(dx: 0, dy: -120, phase: .changed, momentum: [], point: inside), "vertical browsing over cards is never consumed")
        _ = sensor.receive(dx: 0, dy: 0, phase: .ended, momentum: [], point: inside)
        require(TraySwipeRouter.hideDelta(-30, precise: true, inverted: true) > 0, "natural-scroll fingers up does not hide")
        require(TraySwipeRouter.hideDelta(30, precise: true, inverted: true) < 0, "natural-scroll fingers down hides on header")
        var collapses = 0
        // The swipe began below the top. Reaching the top during it must not hide the shelf.
        _ = sensor.receive(dx: 0, dy: -30, phase: .began, momentum: [], point: inside)
        sensor.collapse = { collapses += 1 }
        require(!sensor.receive(dx: 0, dy: -90, phase: .changed, momentum: [], point: inside), "return scroll stays native when it reaches newest row")
        _ = sensor.receive(dx: 0, dy: 0, phase: .ended, momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        require(collapses == 0, "reaching top needs a fresh gesture to hide")
        _ = sensor.receive(dx: 2, dy: -75, phase: .began, momentum: [], point: inside)
        _ = sensor.receive(dx: 0, dy: 0, phase: .ended, momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        require(collapses == 1 && actions.count == 2, "downward pull at top collapses without image action")
        _ = sensor.receive(dx: 0, dy: 90, phase: .began, momentum: [], point: inside)
        _ = sensor.receive(dx: 0, dy: 0, phase: .ended, momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        require(collapses == 1, "upward scroll does not collapse")
        require(TraySwipeRouter.hideDelta(-30, precise: true, inverted: false) < 0, "downward gesture normalizes with natural scrolling off")
        _ = sensor.receive(dx: 0, dy: -90, phase: .began, momentum: [], point: inside)
        _ = sensor.receive(dx: 0, dy: 0, phase: .cancelled, momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        require(collapses == 1, "cancelled downward pull does not collapse")
        sensor.horizontalActions = false
        _ = sensor.receive(dx: 0, dy: -24, phase: [], momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        require(collapses == 2 && actions.count == 2, "single downward wheel tick on header hides without image actions")
        _ = sensor.receive(dx: 0, dy: 24, phase: [], momentum: [], point: inside)
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        require(collapses == 2, "upward wheel tick on header does not hide")
        checkGalleryPointerMovement()
        checkLabelEditing()


    }
    static func checkGalleryPointerMovement() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShotShelf-pointer-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ShotStore(root: root)
        let shots = (1...5).map { i in
            Shot(id: UUID(), filename: "fixture.png", originalName: "Item \(i).png",
                 created: Date(), fingerprint: "test-\(i)")
        }
        let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        try! AnnotationModel(image: image).png().write(to: store.imageURL(shots[0]))
        let host = NSHostingView(rootView: LibraryGrid(sections: [("Today", shots)], store: store,
            selection: [], select: { _ in }, menu: { _ in NSMenu() }, trash: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 340), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func collection(in view: NSView) -> NSCollectionView? {
            if let grid = view as? NSCollectionView { return grid }
            return view.subviews.compactMap { collection(in: $0) }.first
        }
        guard let grid = collection(in: host) else { fatalError("Gallery did not load") }
        func mouse(_ type: NSEvent.EventType, item: Int, dx: CGFloat = 0, dy: CGFloat = 0, shift: Bool = false) -> NSEvent {
            let rect = grid.layoutAttributesForItem(at: IndexPath(item: item, section: 0))!.frame
            let point = grid.convert(CGPoint(x: rect.midX + dx, y: rect.midY + dy), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: shift ? [.shift] : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(mouse(.leftMouseUp, item: 0), atStart: true)
        grid.mouseDown(with: mouse(.leftMouseDown, item: 0))
        grid.mouseDown(with: mouse(.leftMouseDown, item: 4, shift: true))
        require(grid.selectionIndexPaths.count == 5, "Shift-click first through fifth selects five")
        NSApp.postEvent(mouse(.leftMouseUp, item: 2, dx: 2, dy: 1), atStart: true)
        NSApp.postEvent(mouse(.leftMouseDragged, item: 2, dx: 2, dy: 1), atStart: true)
        NSApp.postEvent(mouse(.leftMouseDragged, item: 2, dx: 1), atStart: true)
        grid.mouseDown(with: mouse(.leftMouseDown, item: 2))
        let remaining = grid.selectionIndexPaths
        require(Set(remaining.map(\.item)) == [0, 1, 3, 4], "one- and two-point mouse movement excludes only the middle screenshot")
        let delegate = grid.delegate!
        require(delegate.collectionView?(grid, canDragItemsAt: remaining, with: mouse(.leftMouseDragged, item: 0, dx: 20)) == true, "four remaining photos are draggable")
        let urls = remaining.compactMap { path in delegate.collectionView?(grid, pasteboardWriterForItemAt: path) as? NSURL }
        require(Set(urls.compactMap { $0.lastPathComponent }) == ["Item 1.png", "Item 2.png", "Item 4.png", "Item 5.png"], "group drag supplies the four expected filenames")
        if let first = urls.first { try? FileManager.default.removeItem(at: (first as URL).deletingLastPathComponent()) }
    }

    static func checkLabelEditing() {
        let model = AnnotationModel(image: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 300, height: 200)))
        let canvas = MarkCanvasView(model: model)
        let window = AnnotationWindow(contentRect: CGRect(x: 0, y: 0, width: 324, height: 224), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = canvas
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        canvas.frame = CGRect(x: 0, y: 0, width: 324, height: 224)
        model.choose(.text)
        model.customize { $0.color = .blue; $0.fontSize = 24 }
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 42, y: 172), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        canvas.mouseDown(with: click)
        guard let field = canvas.subviews.compactMap({ $0 as? NSTextField }).first else { fatalError("Missing inline label editor") }
        guard let typing = field.currentEditor() as? NSTextView else { fatalError("Label field did not receive focus") }
        typing.insertText("Review", replacementRange: typing.selectedRange())
        let png = try! model.png()
        require(model.marks.count == 1 && model.marks[0].label == "Review", "export commits active inline label")
        let rect = model.marks[0].rect
        require(abs(rect.minX - 30) < 1 && abs(rect.maxY - 160) < 1, "label starts at clicked image coordinates")
        let bitmap = NSBitmapImageRep(data: png)!
        let bluePixels = (Int(rect.minX)..<Int(rect.maxX)).contains { x in
            (Int(200 - rect.maxY)..<Int(200 - rect.minY)).contains { y in
                guard let color = bitmap.colorAt(x: x, y: y) else { return false }
                return color.blueComponent > 0.9 && color.redComponent < 0.2
            }
        }
        require(bluePixels, "flattened PNG contains chosen text color at click")
        model.customize { $0.fontSize = 48 }
        require(model.marks[0].rect.height > rect.height && model.marks[0].rect.maxY == rect.maxY, "font size updates label at same anchor")
        model.undo()
        require(model.marks[0].fontSize == 24, "undo label size")
    }

    static func runWatcherTiming() async {
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShotShelf-latency-\(UUID().uuidString)")
            let folder = root.appendingPathComponent("Captures")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = ShotStore(root: root.appendingPathComponent("Library"))
            let watcher = ScreenshotWatcher()
            watcher.start(folder: folder, store: store)
            let readyDeadline = Date().addingTimeInterval(3)
            while !watcher.isReady && Date() < readyDeadline { try await Task.sleep(nanoseconds: 10_000_000) }
            require(watcher.isReady, "event watcher baseline")
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1424, pixelsHigh: 344, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let png = bitmap.representation(using: .png, properties: [:])!
            let file = folder.appendingPathComponent("Screenshot timing.png")
            let start = Date()
            try png.write(to: file, options: .atomic)
            while store.shots.isEmpty && Date().timeIntervalSince(start) < 1.5 { try await Task.sleep(nanoseconds: 10_000_000) }
            let elapsed = Date().timeIntervalSince(start)
            require(store.shots.count == 1 && elapsed < 1, "notification-driven capture under one second")
            let size = TrayLayout.imageSize(file)
            require(abs(size.height / size.width - 344.0 / 1424.0) < 0.001, "wide screenshot has no letterboxing")
            print(String(format: "PASS: capture imported in %.0f ms; wide preview %.1f × %.1f pt", elapsed * 1000, size.width, size.height))
        } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
    }
    static func run() {
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShotShelf-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = root.appendingPathComponent("Screenshot test.png")
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 900, height: 300).fill()
            ("SCREENSHOT ORGANIZER 12345" as NSString).draw(at: NSPoint(x: 35, y: 120), withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
            NSGraphicsContext.restoreGraphicsState()
            try bitmap.representation(using: .png, properties: [:])!.write(to: fixture)
            if let destination = ProcessInfo.processInfo.environment["SHOTSHELF_FIXTURE_PATH"] {
                try Data(contentsOf: fixture).write(to: URL(fileURLWithPath: destination), options: .atomic)
            }
            let store = ShotStore(root: root.appendingPathComponent("Library"))
            guard let id = store.ingest(fixture, announce: false) else { throw AppFailure(message: "Import failed") }
            require(store.shots.count == 1, "image import")
            let savedFilename = store.shots[0].filename
            require(store.rename(id, to: "Product demo"), "rename succeeds")
            require(ShotStore(root: store.root).shots[0].originalName == "Product demo.png", "rename persists with image extension")
            require(store.shots[0].filename == savedFilename && FileManager.default.fileExists(atPath: fixture.path), "rename preserves stored and original files")
            require(!store.rename(id, to: "../escape"), "rename rejects path components")
            store.error = nil
            let exportStore = ShotStore(root: root.appendingPathComponent("ExportTests"))
            let first = exportStore.ingest(fixture)!
            var secondBytes = try Data(contentsOf: fixture)
            secondBytes.append(0)
            let secondFile = root.appendingPathComponent("Second.png")
            try secondBytes.write(to: secondFile)
            let second = exportStore.ingest(secondFile)!
            _ = exportStore.ingest(secondFile)
            require(exportStore.selected == first, "new and duplicate captures preserve selection")
            for id in [first, second] { require(exportStore.rename(id, to: "Shared"), "set export name") }
            let exports = exportStore.shareFiles(exportStore.shots)!
            defer { try? FileManager.default.removeItem(at: exports[first]!.deletingLastPathComponent()) }
            require(Set(exports.values.map(\.lastPathComponent)) == ["Shared.png", "Shared (2).png"], "group export preserves names and resolves collisions")
            for shot in exportStore.shots {
                require(FileManager.default.contentsEqual(atPath: exports[shot.id]!.path, andPath: exportStore.imageURL(shot).path), "export bytes match original")
            }
            let cleanupRoot = root.appendingPathComponent("ShareCleanup")
            let protected = cleanupRoot.appendingPathComponent("ShotShelf-share-" + UUID().uuidString, isDirectory: true)
            let expired = cleanupRoot.appendingPathComponent("ShotShelf-share-" + UUID().uuidString)
            let fresh = cleanupRoot.appendingPathComponent("ShotShelf-share-" + UUID().uuidString)
            let unrelated = cleanupRoot.appendingPathComponent("ShotShelf-share-other")
            for dir in [protected, expired, fresh, unrelated] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if dir != fresh { try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: dir.path) }
            }
            ShotStore.cleanShareFolders(in: cleanupRoot, olderThan: Date().addingTimeInterval(-600),
                                        keeping: [protected.resolvingSymlinksInPath().standardizedFileURL])
            require(!FileManager.default.fileExists(atPath: expired.path), "expired export removed")
            require([fresh, protected, unrelated].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "fresh exports, clipboard exports and unrelated folders survive")
            let missing = exportStore.shots[0]
            exportStore.update(missing.id) { $0.notes = "Keep these notes" }
            try FileManager.default.removeItem(at: exportStore.imageURL(missing))
            exportStore.trash(missing)
            let afterMissingFile = ShotStore(root: exportStore.root)
            require(afterMissingFile.shots.first(where: { $0.id == missing.id })?.notes == "Keep these notes" && !exportStore.canUndoTrash, "missing file preserves metadata after reopening")
            let failing = ShotStore(root: root.appendingPathComponent("FailedSave"))
            try FileManager.default.createDirectory(at: failing.root.appendingPathComponent("library.json"), withIntermediateDirectories: true)
            require(failing.ingest(fixture, announce: false) == nil && failing.shots.isEmpty, "failed index write does not announce successful import")
            let corruptRoot = root.appendingPathComponent("CorruptLibrary")
            let healthy = ShotStore(root: corruptRoot)
            _ = healthy.createCollection("Keep me")
            let collectionData = try Data(contentsOf: corruptRoot.appendingPathComponent("collections.json"))
            try Data("broken".utf8).write(to: corruptRoot.appendingPathComponent("library.json"))
            let corrupt = ShotStore(root: corruptRoot)
            require(corrupt.createCollection("Replacement") == nil, "unreadable library cannot overwrite collections")
            let preservedCollections = try Data(contentsOf: corruptRoot.appendingPathComponent("collections.json"))
            require(preservedCollections == collectionData, "existing collection file preserved after library failure")
            _ = store.ingest(fixture, announce: false); require(store.shots.count == 1, "duplicate prevention")
            store.update(id) { $0.tags = "travel, design"; $0.notes = "Remember Kyoto"; $0.pinned = true }
            store.query = "kyoto travel"; require(store.filtered.count == 1, "search notes and tags")
            store.query = "absent"; require(store.filtered.isEmpty, "search excludes nonmatches")
            let collection = store.createCollection("Design")!
            store.addToCollection(collection, ids: [id])
            store.selectedCollection = collection; store.query = ""
            require(store.filtered.count == 1, "collection membership filter")
            store.bulkTags("Ideas, design", ids: [id])
            require(store.shots[0].tags == "travel, design, Ideas", "bulk tags preserve and deduplicate")
            store.bulkTags("TRAVEL", ids: [id], remove: true)
            require(store.shots[0].tags == "design, Ideas", "bulk tag removal is case insensitive")
            let restored = ShotStore(root: store.root);
            require(restored.collections.first?.shotIDs.contains(id) == true, "collections persist")
            store.removeFromCollection(collection, ids: [id])
            require(store.filtered.isEmpty && store.shots.count == 1, "collection removal keeps original")
 require(restored.shots.first?.notes == "Remember Kyoto", "persistent notes")
            require(restored.shots.first?.pinned == true, "persistent pins")
            let text = try OCR.read(fixture); require(text.contains("12345"), "Vision OCR")
            require(ScreenshotWatcher.isScreenshot(fixture), "screenshot recognition")
            require(!ScreenshotWatcher.isScreenshot(root.appendingPathComponent("holiday.png")), "ignore unrelated images")
            let data = try Collage.render([fixture, fixture, fixture]); require(NSImage(data: data) != nil, "PNG collage export")
            let editor = AnnotationModel(image: CIImage(contentsOf: fixture)!)
            let rect = CGRect(x: 10, y: 10, width: 100, height: 80)
            let mark = ScreenshotMark(rect: rect, style: .solid)
            editor.commit([mark])
            let annotated = NSBitmapImageRep(data: try editor.png())!
            require(annotated.pixelsWide == 900 && annotated.pixelsHigh == 300, "annotation preserves pixel dimensions")
            require(annotated.colorAt(x: 50, y: 250)!.redComponent < 0.01, "solid rectangle flattens to black in correct image coordinates")
            require(annotated.colorAt(x: 50, y: 50)!.redComponent > 0.99, "unmarked pixels preserved")
            editor.commit([ScreenshotMark(rect: rect, style: .blur)])
            editor.undo()
            require(editor.marks == [mark], "annotation undo restores previous marks")
            let outline = ScreenshotMark(rect: rect, style: .outline)
            editor.commit([outline])
            let outlined = NSBitmapImageRep(data: try editor.png())!
            require(outlined.colorAt(x: 10, y: 250)!.greenComponent < 0.8 && outlined.colorAt(x: 50, y: 250)!.greenComponent > 0.99, "outline draws edges and preserves interior")
            editor.selected = 0
            editor.customize { $0.color = .blue; $0.weight = 2 }
            let blue = NSBitmapImageRep(data: try editor.png())!.colorAt(x: 13, y: 250)!
            require(blue.blueComponent > 0.9 && blue.redComponent < 0.1, "selected rectangle exports at chosen color and width")
            let changed = editor.marks
            editor.undo()
            require(editor.marks == [outline], "undo custom rectangle appearance")
            editor.redo()
            require(editor.marks == changed, "redo custom rectangle appearance")
            editor.commit([ScreenshotMark(rect: rect, style: .ellipse, color: .blue, weight: 2)])
            let oval = NSBitmapImageRep(data: try editor.png())!
            require((8...15).contains { oval.colorAt(x: $0, y: 250)!.redComponent < 0.4 } && oval.colorAt(x: 50, y: 250)!.redComponent > 0.99, "ellipse exports with transparent interior")
            editor.commit([ScreenshotMark(rect: rect, style: .arrow, color: .blue, weight: 2)])
            let arrow = NSBitmapImageRep(data: try editor.png())!
            require(arrow.colorAt(x: 60, y: 249)!.redComponent < 0.5, "directional arrow exports")
            editor.commit([ScreenshotMark(rect: rect, style: .highlight, color: .blue)])
            let highlight = NSBitmapImageRep(data: try editor.png())!.colorAt(x: 50, y: 250)!
            require(highlight.redComponent > 0.1 && highlight.redComponent < 0.95 && highlight.blueComponent > 0.99, "highlight blends with original pixels")
            editor.commit([mark, ScreenshotMark(rect: rect.insetBy(dx: -10, dy: -10), style: .blur)])
            let blurred = NSBitmapImageRep(data: try editor.png())!
            let edgeValue = blurred.colorAt(x: 10, y: 250)!.redComponent
            require(edgeValue > 0.1 && edgeValue < 0.95, "blur blends the edge within the selected region")
            editor.commit([mark, ScreenshotMark(rect: CGRect(x: 0, y: 0, width: 125, height: 110), style: .pixelate, weight: 2)])
            let mosaic = try editor.png()
            editor.commit([mark])
            let plain = try editor.png()
            require(mosaic != plain, "pixelation alters exported edges")
            let editStore = ShotStore(root: root.appendingPathComponent("EditorLibrary"))
            let originalID = editStore.ingest(fixture, announce: false)!
            let original = try Data(contentsOf: fixture)
            editor.saveCopy(name: fixture.lastPathComponent, store: editStore)
            let preserved = try Data(contentsOf: editStore.imageURL(editStore.shots.first { $0.id == originalID }!))
            require(editStore.shots.count == 2 && preserved == original, "save copy preserves original")
            require(!editor.hasUnsavedMarks, "saving commits the annotation baseline")
            editor.commit([])
            require(editor.hasUnsavedMarks, "new changes need close protection")
            editor.undo()
            require(!editor.hasUnsavedMarks, "undo back to saved annotations is clean")
            editStore.update(originalID) { $0.notes = "Restore my notes"; $0.tags = "keep"; $0.pinned = true }
            let collectionID = editStore.createCollection("Undo fixture")!
            editStore.addToCollection(collectionID, ids: [originalID])
            let trashFixture = editStore.shots.first { $0.id == originalID }!
            editStore.trash(trashFixture)
            require(editStore.canUndoTrash && !editStore.shots.contains { $0.id == originalID }, "trash removes the fixture")
            editStore.undoTrash()
            let orderedIDs = editStore.shots.map(\.id)
            editStore.trashGroup(editStore.shots)
            require(editStore.shots.isEmpty, "group trash removes both library copies")
            editStore.undoTrash()
            require(editStore.shots.map(\.id) == orderedIDs, "one undo restores whole group in order")
            let reopened = ShotStore(root: editStore.root)
            let restoredEntry = reopened.shots.first { $0.id == originalID }
            require(restoredEntry?.notes == "Restore my notes" && restoredEntry?.tags == "keep" && restoredEntry?.pinned == true, "undo trash restores saved metadata")
            let restoredData = try Data(contentsOf: reopened.imageURL(trashFixture))
            require(restoredData == original && reopened.collections.first?.shotIDs.contains(originalID) == true, "undo trash restores image and collection membership")
            let answer = try ClaudeBridge.parse("{\"type\":\"result\",\"result\":\"Test answer\",\"is_error\":false}\n", exitCode: 0)
            require(answer == "Test answer", "AI response parsing")
            do { _ = try ClaudeBridge.parse("{\"type\":\"result\",\"result\":\"Login needed\",\"is_error\":true}", exitCode: 1); throw AppFailure(message: "Error response accepted") } catch let error as AppFailure { require(error.message == "Login needed", "AI errors surfaced") }
            let watched = root.appendingPathComponent("Watched")
            try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
            let watcherStore = ShotStore(root: root.appendingPathComponent("WatcherLibrary"))
            let watcher = ScreenshotWatcher()
            watcher.start(folder: watched, store: watcherStore); watcher.scan()
            try Data(contentsOf: fixture).write(to: watched.appendingPathComponent("Screenshot new.png"))
            watcher.scan(); require(watcherStore.shots.isEmpty, "wait for stable capture")
            watcher.scan(); require(watcherStore.shots.count == 1, "capture folder ingestion")
            let unavailable = root.appendingPathComponent("Later")
            let lateStore = ShotStore(root: root.appendingPathComponent("LateLibrary"))
            let lateWatcher = ScreenshotWatcher(); lateWatcher.start(folder: unavailable, store: lateStore)
            try FileManager.default.createDirectory(at: unavailable, withIntermediateDirectories: true)
            try Data(contentsOf: fixture).write(to: unavailable.appendingPathComponent("Screenshot old.png"))
            lateWatcher.scan(); lateWatcher.scan(); require(lateStore.shots.isEmpty, "permission recovery does not import old files")
            try Data("invalid".utf8).write(to: store.root.appendingPathComponent("library.json"))
            let recovered = ShotStore(root: store.root)
            require(!recovered.shots.isEmpty, "damaged index backup recovery")
            try Data("second invalid".utf8).write(to: store.root.appendingPathComponent("library.json"))
            _ = ShotStore(root: store.root)
            let recoveries = try FileManager.default.contentsOfDirectory(atPath: store.root.path).filter { $0.hasPrefix("library.recovery") }
            require(recoveries.count == 2, "consecutive damaged indexes are both preserved")
            let tray = TrayState(preferences: nil)
            let sizes = [CGSize(width: 242, height: 100), CGSize(width: 85, height: 24), CGSize(width: 112, height: 153), CGSize(width: 85, height: 48), CGSize(width: 242, height: 55)]
            require(TraySizing.height(content: 140, available: 1000, fraction: 0.8) == 140, "short shelf fits its content")
            require(TraySizing.height(content: 1400, available: 1000, fraction: 0.8) == 800, "long shelf grows beyond three previews and caps at display fraction")
            require(TraySizing.height(content: 1400, available: 600, fraction: 2) == 600, "shelf limit clamps to smaller display")
            require(TraySizing.height(content: 1400, available: 1000, fraction: 0.4) == 400, "custom shelf height limits overflow")
            let packed = PackedTrayRow.make(sizes)
            require(packed.map(\.columns) == [[[0]], [[1, 3], [2]], [[4]]], "small captures share space beside portrait in chronological order")
            var history = (0..<10).map { _ in
                var shot = store.shots[0]
                shot.id = UUID()
                return shot
            }
            let oldIDs = history.map(\.id)
            require(tray.filmThumbnails(history).map(\.id) == Array(oldIDs[1...3]), "first strip contains three older captures")
            tray.turnPage(1, shots: history)
            tray.filmID = oldIDs[4]
            var incoming = history[0]
            incoming.id = UUID()
            history.insert(incoming, at: 0)
            let held = tray.displayed(history)
            require(held.map(\.id) == oldIDs && tray.filmID == oldIDs[4], "new import preserves browsing order and selected preview")
            require(tray.filmThumbnails(held).map(\.id) == Array(oldIDs[4...6]), "second strip preserves its thumbnails after import")
            tray.turnPage(1, shots: held)
            tray.turnPage(1, shots: held)
            require(tray.filmThumbnails(held).last?.id == oldIDs.last && tray.page(held.count) == 2, "last page is reachable and bounded")
            tray.latest()
            require(tray.displayed(history).first?.id == incoming.id && tray.filmID == nil && tray.filmPage == 0, "back to latest follows incoming captures")
            require(tray.visible(store.shots).count == 1, "tray shows saved screenshots")
            tray.collapsed = true
            require(tray.visible(store.shots).count == 1 && tray.collapsed, "collapse preserves screenshots")
            tray.dismiss(id)
            require(tray.visible(store.shots).isEmpty && store.shots.count == 1, "tray dismissal preserves library")
            var left = TraySwipeTracker(); _ = left.change(dx: -90, dy: 3)
            require(left.result(cancelled: false) == .archive, "left swipe archives")
            var right = TraySwipeTracker(); _ = right.change(dx: 90, dy: 2)
            require(right.result(cancelled: false) == .trash, "right swipe trashes")
            var vertical = TraySwipeTracker(); _ = vertical.change(dx: 4, dy: 30); _ = vertical.change(dx: 100, dy: 0)
            require(vertical.result(cancelled: false) == nil, "vertical scrolling cannot delete")
            var short = TraySwipeTracker(); _ = short.change(dx: 40, dy: 0)
            require(short.result(cancelled: false) == nil, "short swipe cancels")
            require(right.result(cancelled: true) == nil, "cancelled swipe cannot delete")
            if CommandLine.arguments.contains("--ai-smoke") {
                let answer = try ClaudeBridge.ask(image: fixture, prompt: "This is a synthetic test image created by the app developer. Reply with the five digit number visible in it, and nothing else.")
                require(answer.contains("12345"), "live Claude vision on generated test image")
            }
            print("PASS: All self-tests passed. Import, deduplication, search, persistence, OCR, classification, collage, AI parsing.")
        } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
    }
    static func require(_ condition: @autoclosure () -> Bool, _ label: String) { if !condition() { fputs("FAIL: \(label)\n", stderr); exit(1) }; print("PASS: \(label)") }
}
