import AppKit
import SwiftUI
import ScreenCaptureKit
import AVFoundation

@MainActor protocol WindowCaptureSession: AnyObject {
    func stop() async
}

@available(macOS 15.0, *)
@MainActor final class WindowCapture: NSObject, WindowCaptureSession, SCRecordingOutputDelegate, SCStreamDelegate {
    private var stream: SCStream?
    private var finished = false
    private var started = false
    private var stopRequested = false
    private let completion: (Error?) -> Void
    init(completion: @escaping (Error?) -> Void) { self.completion = completion }
    func start(window: SCWindow, destination: URL, fps: Int32) async throws {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let size = Self.pixelSize(rect: filter.contentRect, scale: scale)
        config.width = Int(size.width); config.height = Int(size.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: fps)
        config.preservesAspectRatio = true
        config.scalesToFit = true
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = true
        config.capturesAudio = false; config.captureMicrophone = false
        let outputConfig = SCRecordingOutputConfiguration()
        outputConfig.outputURL = destination
        outputConfig.outputFileType = .mov
        outputConfig.videoCodecType = outputConfig.availableVideoCodecTypes.contains(.hevc) ? .hevc : .h264
        let output = SCRecordingOutput(configuration: outputConfig, delegate: self)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        self.stream = stream
        try stream.addRecordingOutput(output)
        do { try await stream.startCapture() }
        catch {
            finished = true
            try? await stream.stopCapture()
            throw error
        }
        started = true
        if finished { try? await stream.stopCapture() }
        else if stopRequested { await stop() }
    }
    static func pixelSize(rect: CGRect, scale: CGFloat) -> CGSize {
        CGSize(width: max(2, floor(rect.width * scale / 2) * 2),
               height: max(2, floor(rect.height * scale / 2) * 2))
    }
    func stop() async {
        guard !finished else { return }
        stopRequested = true
        guard started else { return }
        Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            if !self.finished { self.finish(AppFailure(message: "Window recording did not finish in time. Retry the preserved raw file.")) }
        }
        do { try await stream?.stopCapture() }
        catch { finish(error) }
    }
    private func finish(_ error: Error?) {
        guard !finished else { return }
        finished = true
        let current = stream; stream = nil
        if error != nil { Task { try? await current?.stopCapture() } }
        completion(error)
    }
    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.finish(nil) }
    }
    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in self.finish(error) }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.finish(error) }
    }
}

@available(macOS 15.0, *)
struct WindowRecordingPicker: View {
    let choose: (SCWindow) -> Void
    let cancel: () -> Void
    @State private var windows: [SCWindow] = []
    @State private var selected: CGWindowID?
    @State private var loading = true
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a window").font(.title2.weight(.semibold))
            Text("Only this window is recorded, even when another window covers it. Keep it open and unminimized while recording.")
                .font(.callout).foregroundStyle(.secondary)
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            List(selection: $selected) {
                ForEach(windows, id: \.windowID) { window in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(window.owningApplication?.applicationName ?? "Application").fontWeight(.medium)
                        Text(window.title?.isEmpty == false ? window.title! : "Untitled window")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }.tag(window.windowID)
                }
            }
            if !loading && windows.isEmpty && error == nil { Text("No available windows. Open the app you want to record, then refresh.").font(.callout) }
            HStack {
                Button("Refresh") { Task { await load() } }.disabled(loading)
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Record selected window") {
                    if let window = windows.first(where: { $0.windowID == selected }) { choose(window) }
                }.disabled(selected == nil || loading).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 560, height: 420).task { await load() }
    }
    @MainActor private func load() async {
        loading = true; error = nil; selected = nil
        defer { loading = false }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            error = "Allow ShotShelf in System Settings → Privacy & Security → Screen Recording, then reopen it if macOS asks."
            windows = []; return
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let currentPID = ProcessInfo.processInfo.processIdentifier
            let available = content.windows.filter { window in
                guard let app = window.owningApplication else { return false }
                return window.windowLayer == 0 && window.frame.width > 60 &&
                    window.frame.height > 60 && app.processID != currentPID
            }
            func sortKey(_ window: SCWindow) -> String {
                (window.owningApplication?.applicationName ?? "") + (window.title ?? "")
            }
            windows = available.sorted { sortKey($0).localizedCaseInsensitiveCompare(sortKey($1)) == .orderedAscending }
        } catch { self.error = error.localizedDescription; windows = [] }
    }
}
