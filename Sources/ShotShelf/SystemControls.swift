import AppKit
import SwiftUI
import ServiceManagement

@MainActor final class LoginItemController: ObservableObject {
    @Published var enabled = SMAppService.mainApp.status == .enabled
    @Published var requiresApproval = SMAppService.mainApp.status == .requiresApproval
    @Published var message: String?
    func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            refresh()
        } catch { refresh(); message = "Could not change launch at login: \(error.localizedDescription)" }
    }
    func refresh() {
        enabled = SMAppService.mainApp.status == .enabled
        requiresApproval = SMAppService.mainApp.status == .requiresApproval
        message = requiresApproval ? "macOS requires approval in Login Items." : nil
    }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

enum TrayHandleStyle: String, CaseIterable {
    case line = "Line", dots = "Dots", chevron = "Chevron", none = "None"

    var image: NSImage {
        NSImage(size: NSSize(width: 32, height: 14), flipped: false) { _ in
            let path = NSBezierPath()
            switch self {
            case .line:
                path.appendRoundedRect(NSRect(x: 2, y: 5, width: 28, height: 4), xRadius: 2, yRadius: 2)
            case .dots:
                for x in [8, 14, 20] { path.appendOval(in: NSRect(x: x, y: 5, width: 4, height: 4)) }
            case .chevron:
                path.move(to: CGPoint(x: 10, y: 9))
                path.line(to: CGPoint(x: 16, y: 4))
                path.line(to: CGPoint(x: 22, y: 9))
                path.line(to: CGPoint(x: 22, y: 11))
                path.line(to: CGPoint(x: 16, y: 6.5))
                path.line(to: CGPoint(x: 10, y: 11))
                path.close()
            case .none: return true
            }
            NSColor(white: 0.48, alpha: 1).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.6).setStroke()
            path.lineWidth = 0.7
            path.stroke()
            return true
        }
    }
}

/// Native button receives first clicks even while another application is active.
final class HideTrayButton: NSButton {
    var hide: (() -> Void)?
    var resize: ((CGFloat) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        image.draw(at: CGPoint(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2),
                   from: .zero, operation: .sourceOver, fraction: isHighlighted ? 0.7 : 1)
    }
    override func mouseDown(with event: NSEvent) {
        let start = NSEvent.mouseLocation
        guard let screen = window?.screen else { return }
        let available = max(1, screen.visibleFrame.height - 36)
        let fraction = UserDefaults.standard.object(forKey: "trayHeightFraction") as? Double ?? 0.8
        let initialHeight = TraySizing.height(content: available, available: available, fraction: fraction)
        var dragged = false
        highlight(true)
        defer { highlight(false) }
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseDragged {
                let delta = NSEvent.mouseLocation.y - start.y
                if abs(delta) > 4 { dragged = true }
                if dragged { resize?(initialHeight + delta) }
            }
            if next.type == .leftMouseUp {
                let inside = bounds.contains(convert(next.locationInWindow, from: nil))
                if inside && !dragged { hide?() }
                return
            }
        }
    }
}
struct TrayHideButton: NSViewRepresentable {
    let style: TrayHandleStyle
    let hide: () -> Void
    let resize: (CGFloat) -> Void
    func makeNSView(context: Context) -> HideTrayButton {
        let button = HideTrayButton()
        button.title = ""
        button.isBordered = false
        button.setAccessibilityLabel("Hide screenshots")
        button.toolTip = "Drag to set shelf height; click or swipe down to hide"
        button.resize = resize
        button.hide = hide
        button.target = context.coordinator
        button.action = #selector(Coordinator.activate)
        return button
    }
    func updateNSView(_ view: HideTrayButton, context: Context) { view.image = style.image; view.hide = hide; view.resize = resize; context.coordinator.hide = hide }
    func makeCoordinator() -> Coordinator { Coordinator(hide) }
    final class Coordinator: NSObject {
        var hide: () -> Void
        init(_ hide: @escaping () -> Void) { self.hide = hide }
        @objc func activate() { hide() }
    }
}
