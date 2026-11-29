import AppKit
import SwiftUI
import CoreImage

struct ShotActions: View {
    let shot: Shot
    let app: AppDelegate
    @AppStorage("floatingEnabled") private var floating = true
    var body: some View {
        Button("Annotate…") { app.imageWindows.annotate(shot, store: app.store) }
        if floating {
            Button("Float on Screen") { app.imageWindows.float(shot, store: app.store) }
        }
    }
}

@MainActor final class ImageWindows: NSObject, NSWindowDelegate {
    private var references: [UUID: NSPanel] = [:]
    private var editors: [UUID: NSWindow] = [:]
    var lockChanged: ((Bool) -> Void)?

    func float(_ shot: Shot, store: ShotStore) {
        guard UserDefaults.standard.bool(forKey: "floatingEnabled") else { return }
        if let panel = references[shot.id] {
            panel.ignoresMouseEvents = false
            updateLocks()
            panel.makeKeyAndOrderFront(nil)
            return
        }
        guard let image = NSImage(contentsOf: store.imageURL(shot)), image.size.width > 0, image.size.height > 0 else {
            NSAlert(error: AppFailure(message: "Could not open this screenshot.")).runModal()
            return
        }
        let scale = min(1, 480 / image.size.width, 380 / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let panel = ShelfPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = shot.originalName
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.contentAspectRatio = image.size
        panel.isReleasedWhenClosed = false
        panel.onDismiss = { [weak panel] in panel?.close() }
        let view = NSImageView()
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown
        let menu = NSMenu()
        let lock = menu.addItem(withTitle: "Click Through (unlock in ShotShelf menu)", action: #selector(lockReference(_:)), keyEquivalent: "")
        lock.target = self
        lock.representedObject = shot.id
        view.menu = menu
        panel.contentView = view
        panel.delegate = self
        references[shot.id] = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func lockReference(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        references[id]?.ignoresMouseEvents = true
        updateLocks()
    }

    func unlock() {
        for panel in references.values { panel.ignoresMouseEvents = false }
        updateLocks()
    }

    private func updateLocks() { lockChanged?(references.values.contains { $0.ignoresMouseEvents }) }

    var visibleReferences: [NSWindow] { references.values.filter { $0.isVisible } }

    func closeReferences() { for panel in Array(references.values) { panel.close() } }

    func annotate(_ shot: Shot, store: ShotStore) {
        if let window = editors[shot.id] { window.makeKeyAndOrderFront(nil); return }
        guard let image = CIImage(contentsOf: store.imageURL(shot), options: [.applyOrientationProperty: true]) else {
            NSAlert(error: AppFailure(message: "Could not open this screenshot.")).runModal()
            return
        }
        let model = AnnotationModel(image: image)
        let window = AnnotationWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.model = model
        window.saveCopy = { model.saveCopy(name: shot.originalName, store: store) }
        window.title = "Annotate — " + shot.originalName
        window.minSize = CGSize(width: 550, height: 280)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: AnnotationEditor(model: model, store: store, name: shot.originalName))
        editors[shot.id] = window
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let window = sender as? AnnotationWindow, let model = window.model else { return true }
        model.finishTyping?()
        guard model.hasUnsavedMarks else { return true }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = "Save your annotations?"
        alert.informativeText = window.title
        alert.addButton(withTitle: "Save Copy")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Discard")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return window.saveCopy?() == true
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func approveQuit() -> Bool {
        Array(editors.values).allSatisfy { windowShouldClose($0) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        references = references.filter { $0.value !== window }
        editors = editors.filter { $0.value !== window }
        updateLocks()
    }
}
