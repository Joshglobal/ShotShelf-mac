import AppKit
import Carbon
import SwiftUI

struct CaptureShortcut: Codable, Equatable {
    var digit: Int
    var modifiers: UInt32
    static let keys: [UInt32] = [UInt32(kVK_ANSI_0), UInt32(kVK_ANSI_1), UInt32(kVK_ANSI_2), UInt32(kVK_ANSI_3), UInt32(kVK_ANSI_4), UInt32(kVK_ANSI_5), UInt32(kVK_ANSI_6), UInt32(kVK_ANSI_7), UInt32(kVK_ANSI_8), UInt32(kVK_ANSI_9)]
    static let modifierOptions: [(String, UInt32)] = [("⌥", UInt32(optionKey)), ("⌥⇧", UInt32(optionKey | shiftKey)), ("⌃⇧", UInt32(controlKey | shiftKey)), ("⌘⇧", UInt32(cmdKey | shiftKey)), ("⌥⇧⌘", UInt32(optionKey | shiftKey | cmdKey))]
    var valid: Bool { (0...9).contains(digit) && Self.modifierOptions.contains { $0.1 == modifiers } }
    var reserved: Bool { modifiers == UInt32(cmdKey | shiftKey) && [2, 3, 4, 5].contains(digit) }
    var label: String { (Self.modifierOptions.first { $0.1 == modifiers }?.0 ?? "") + String(digit) }
}

enum CaptureAction: UInt32, CaseIterable {
    case area = 2, repeatArea = 3, fullScreen = 4
    var preferenceKey: String {
        switch self { case .area: return "captureAreaShortcut"; case .repeatArea: return "repeatAreaShortcut"; case .fullScreen: return "fullScreenShortcut" }
    }
}

@MainActor final class CaptureShortcuts: ObservableObject {
    @Published private(set) var area: CaptureShortcut
    @Published private(set) var repeatArea: CaptureShortcut
    @Published private(set) var fullScreen: CaptureShortcut
    @Published var message: String?
    var onChange: (() -> Void)?
    private var refs: [CaptureAction: EventHotKeyRef] = [:]
    private let preferences: UserDefaults
    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        func read(_ key: String, digit: Int) -> CaptureShortcut {
            if let data = preferences.data(forKey: key), let shortcut = try? JSONDecoder().decode(CaptureShortcut.self, from: data), shortcut.valid, !shortcut.reserved { return shortcut }
            return CaptureShortcut(digit: digit, modifiers: UInt32(controlKey | shiftKey))
        }
        area = read("captureAreaShortcut", digit: 4)
        repeatArea = read("repeatAreaShortcut", digit: 5)
        fullScreen = read("fullScreenShortcut", digit: 3)
    }
    func shortcut(for action: CaptureAction) -> CaptureShortcut {
        switch action { case .area: return area; case .repeatArea: return repeatArea; case .fullScreen: return fullScreen }
    }
    func install() {
        var failures: [String] = []
        for action in CaptureAction.allCases {
            register(shortcut(for: action), action: action, persist: false)
            if let message { failures.append(message) }
        }
        message = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }
    func set(_ shortcut: CaptureShortcut, action: CaptureAction) {
        register(shortcut, action: action, persist: true)
    }
    private func register(_ shortcut: CaptureShortcut, action: CaptureAction, persist: Bool) {
        guard shortcut.valid else { message = "Choose a modifier and a number key."; return }
        guard !shortcut.reserved else { message = "⌘⇧3, ⌘⇧4 and ⌘⇧5 belong to macOS; ⌘⇧2 opens ShotShelf’s tray. Choose another combination."; return }
        guard !CaptureAction.allCases.contains(where: { $0 != action && self.shortcut(for: $0) == shortcut }) else { message = "Choose a different shortcut for each capture action."; return }
        let old = refs[action]
        if old != nil && shortcut == self.shortcut(for: action) { message = nil; return }
        var next: EventHotKeyRef?
        let result = RegisterEventHotKey(CaptureShortcut.keys[shortcut.digit], shortcut.modifiers,
                                        EventHotKeyID(signature: 0x53484C46, id: action.rawValue),
                                        GetApplicationEventTarget(), 0, &next)
        guard result == noErr else { message = "\(shortcut.label) is unavailable. Choose another shortcut; menu commands still work."; return }
        if let old { UnregisterEventHotKey(old) }
        refs[action] = next
        switch action { case .area: area = shortcut; case .repeatArea: repeatArea = shortcut; case .fullScreen: fullScreen = shortcut }
        if persist, let data = try? JSONEncoder().encode(shortcut) { preferences.set(data, forKey: action.preferenceKey) }
        message = nil
        onChange?()
    }
}

struct CaptureShortcutSettings: View {
    @ObservedObject var shortcuts: CaptureShortcuts
    private func row(_ title: String, action: CaptureAction) -> some View {
        let current = shortcuts.shortcut(for: action)
        return HStack {
            Text(title)
            Spacer()
            Picker("Modifiers for " + title, selection: Binding(get: { current.modifiers }, set: { shortcuts.set(CaptureShortcut(digit: current.digit, modifiers: $0), action: action) })) {
                ForEach(CaptureShortcut.modifierOptions, id: \.1) { Text($0.0).tag($0.1) }
            }.labelsHidden().frame(width: 95)
            Picker("Key for " + title, selection: Binding(get: { current.digit }, set: { shortcuts.set(CaptureShortcut(digit: $0, modifiers: current.modifiers), action: action) })) {
                ForEach(0...9, id: \.self) { Text(String($0)).tag($0) }
            }.labelsHidden().frame(width: 60)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Capture shortcuts").font(.headline)
            row("Entire screen", action: .fullScreen)
            row("Choose area", action: .area)
            row("Repeat last area", action: .repeatArea)
            if let message = shortcuts.message { Text(message).font(.caption).foregroundStyle(.red) }
            Text("Changes apply immediately. Entire screen captures the display under your pointer. Choose an area in ShotShelf once before repeating it. macOS: ⌘⇧4 selects an area; ⌘⇧3 captures the full screen.").font(.caption).foregroundStyle(.secondary)
            Button("Open Screen Recording settings") { AreaCapture.openPermissionSettings() }
        }
    }
}
