import AppKit
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import ScreenCaptureKit

enum RecordingQuality: String, CaseIterable, Identifiable {
    case compact = "Small · 540p", balanced = "Balanced · 720p"
    case fullHD = "Product · 1080p", original = "Product · Original size"
    var id: String { rawValue }
    var fps: Int32 { self == .compact || self == .balanced ? 24 : 30 }
    var preset: String {
        switch self {
        case .compact: return AVAssetExportPreset960x540
        case .balanced: return AVAssetExportPreset1280x720
        case .fullHD: return AVAssetExportPreset1920x1080
        case .original: return AVAssetExportPresetHighestQuality
        }
    }
    var hint: String {
        switch self {
        case .compact, .balanced: return "Smaller files for quick sharing."
        case .fullHD: return "Sharper product demos. Larger files; up to 1080p."
        case .original: return "Keeps captured pixel dimensions, including Retina. Largest files."
        }
    }
}
// The only cross-task operation is AVFoundation's asynchronous export cancellation.
private final class ExportCancellation: @unchecked Sendable {
    let session: AVAssetExportSession
    init(_ session: AVAssetExportSession) { self.session = session }
    func cancel() { session.cancelExport() }
    var progress: Float { session.progress }
}
enum VideoCompressor {
    static func export(source: URL, destination: URL, quality: RecordingQuality, progress: (@Sendable (Float) -> Void)? = nil) async throws {
        let asset = AVURLAsset(url: source)
        guard let sourceTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw AppFailure(message: "The recording contains no video. Try recording a longer clip.")
        }
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, duration.seconds > 0 else { throw AppFailure(message: "The recording is empty.") }
        // Copy video only: microphone and system audio never enter the shared file.
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AppFailure(message: "Could not prepare video.")
        }
        let timeRange = try await sourceTrack.load(.timeRange)
        try track.insertTimeRange(timeRange, of: sourceTrack, at: .zero)
        track.preferredTransform = try await sourceTrack.load(.preferredTransform)
        guard let exporter = AVAssetExportSession(asset: composition, presetName: quality.preset) else {
            throw AppFailure(message: "This Mac could not prepare MP4 compression.")
        }
        let video = AVMutableVideoComposition(propertiesOf: composition)
        video.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        video.frameDuration = CMTime(value: 1, timescale: quality.fps)
        exporter.videoComposition = video
        exporter.outputURL = destination
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        try Task.checkCancellation()
        let cancellation = ExportCancellation(exporter)
        let progressTask = Task {
            while !Task.isCancelled {
                progress?(cancellation.progress)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { progressTask.cancel() }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 900_000_000_000)
            if !Task.isCancelled { cancellation.cancel() }
        }
        defer { timeout.cancel() }
        await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                exporter.exportAsynchronously { continuation.resume() }
            }
        }, onCancel: { cancellation.cancel() })
        guard exporter.status == .completed else {
            try? FileManager.default.removeItem(at: destination)
            throw exporter.error ?? AppFailure(message: "MP4 compression failed. The original recording is preserved.")
        }
    }
}

@MainActor final class RecordingController: ObservableObject {
    enum Phase { case idle, capturing, stopping, compressing }
    @Published var phase = Phase.idle
    @Published var choosingWindow = false
    private var windowCapture: (any WindowCaptureSession)?
    private var windowSessionID: UUID?
    @Published var quality = RecordingQuality.balanced
    @Published var files: [URL] = []
    @Published var unfinished: [URL] = []
    @Published var message = "Record an area or a specific window. Audio is off."
    @Published var error: String?
    var onChange: (() -> Void)?
    var onFinished: (() -> Void)?
    let directory: URL
    private var process: Process?
    private var inputPipe: Pipe?
    private var compressionTask: Task<Void, Never>?
    private var activeRaw: URL?
    @Published private(set) var exportProgress: Float = 0
    private var cancelRequested = false
    private(set) var recordingID = UUID()
    private(set) var windowReady = false
    private(set) var lastOutput: URL?
    var busy: Bool { phase != .idle }
    init(root: URL) {
        directory = root.appendingPathComponent("Recordings")
        do { try FileManager.default.createDirectory(at: directory.appendingPathComponent("Unfinished"), withIntermediateDirectories: true) }
        catch { self.error = error.localizedDescription }
        refresh()
    }
    func refresh() {
        files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension.lowercased() == "mp4" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        unfinished = ((try? FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("Unfinished"), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "mov" && $0 != activeRaw }
    }
    func start() {
        guard !busy else { return }
        cancelRequested = false; exportProgress = 0
        recordingID = UUID(); lastOutput = nil; windowReady = false
        error = nil
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            error = "Allow ShotShelf in System Settings → Privacy & Security → Screen Recording, then reopen ShotShelf if macOS asks."
            onFinished?(); return
        }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "Recording \(formatter.string(from: Date())) \(UUID().uuidString.prefix(4))"
        let raw = directory.appendingPathComponent("Unfinished/\(name).mov")
        let chosenQuality = quality
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-i", "-v", "-x", raw.path]
        let input = Pipe(); capture.standardInput = input; inputPipe = input
        capture.standardOutput = FileHandle.nullDevice
        capture.standardError = FileHandle.nullDevice
        capture.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.process = nil
                self.inputPipe = nil; self.activeRaw = nil
                let size = (try? raw.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size == 0 {
                    try? FileManager.default.removeItem(at: raw)
                    self.phase = .idle
                    self.message = "No recording saved. Selection was cancelled or capture could not start."
                    self.refresh(); self.onChange?(); self.onFinished?()
                } else {
                    self.phase = .compressing
                    self.compressionTask = Task { await self.compress(raw, quality: chosenQuality) }
                }
            }
        }
        do {
            try capture.run(); process = capture; activeRaw = raw; phase = .capturing
            message = "Select an area to record. Use Stop recording in ShotShelf’s menu when done. Esc cancels selection."
            onChange?()
        } catch { inputPipe = nil; self.error = error.localizedDescription; phase = .idle; onChange?(); onFinished?() }
    }
    @available(macOS 15.0, *)
    func startWindow(_ window: SCWindow) {
        guard !busy else { return }
        cancelRequested = false; exportProgress = 0
        recordingID = UUID()
        choosingWindow = false; error = nil; windowReady = false; lastOutput = nil
        let raw = directory.appendingPathComponent("Unfinished/Window Recording \(UUID().uuidString).mov")
        let chosenQuality = quality
        phase = .capturing; activeRaw = raw
        message = "Recording \(window.owningApplication?.applicationName ?? "selected window"). Use Stop recording when done."
        let sessionID = UUID(); windowSessionID = sessionID
        let capture = WindowCapture { [weak self] error in
            guard let self, self.windowSessionID == sessionID else { return }
            self.windowSessionID = nil
            self.windowCapture = nil; self.activeRaw = nil
            if let error {
                self.error = "Window capture stopped: \(error.localizedDescription). Any raw file is kept under Unfinished, but an interrupted file may not be playable."
                self.phase = .idle; self.message = "Window recording stopped."
                self.refresh(); self.onChange?(); self.onFinished?()
            } else {
                self.phase = .compressing
                self.compressionTask = Task { await self.compress(raw, quality: chosenQuality) }
            }
        }
        windowCapture = capture; onChange?()
        Task {
            do {
                try await capture.start(window: window, destination: raw, fps: chosenQuality.fps)
                if self.windowSessionID == sessionID { self.windowReady = true }
            }
            catch {
                // Start failures may also be reported by the stream delegate.
                guard self.windowSessionID == sessionID, self.windowCapture === capture else { return }
                self.windowSessionID = nil
                self.windowCapture = nil; self.activeRaw = nil; self.phase = .idle
                self.error = "Could not record that window: \(error.localizedDescription)"
                self.message = "Choose another window or try again."
                self.refresh(); self.onChange?(); self.onFinished?()
            }
        }
    }
    func stop() {
        guard phase == .capturing else { return }
        if let windowCapture {
            phase = .stopping; message = "Finishing window capture…"; onChange?()
            Task { await windowCapture.stop() }
            return
        }
        guard let process, process.isRunning else { return }
        phase = .stopping; message = "Finishing capture…"; onChange?()
        process.interrupt()
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard process.isRunning else { return }
            process.terminate()
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
    func retry(_ url: URL) {
        guard !busy else { return }
        cancelRequested = false; exportProgress = 0
        recordingID = UUID(); lastOutput = nil; windowReady = false
        phase = .compressing
        onChange?()
        compressionTask = Task { await compress(url, quality: quality) }
    }
    func cancelCompression() { compressionTask?.cancel() }
    func cancelRecording() {
        cancelRequested = true
        if phase == .capturing { stop() }
        else if phase == .compressing { cancelCompression() }
    }
    private func compress(_ raw: URL, quality: RecordingQuality) async {
        error = nil
        if cancelRequested {
            phase = .idle; message = "Recording cancelled; raw capture preserved."
            error = message; refresh(); onChange?(); onFinished?(); return
        }
        phase = .compressing; message = "Making a smaller MP4…"; onChange?()
        let output = directory.appendingPathComponent(raw.deletingPathExtension().lastPathComponent + "-\(UUID().uuidString.prefix(4)).mp4")
        let staging = directory.appendingPathComponent("Unfinished/\(UUID().uuidString).partial.mp4")
        do {
            try await VideoCompressor.export(source: raw, destination: staging, quality: quality) { [weak self] value in
                Task { @MainActor in self?.exportProgress = value }
            }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: staging, to: output)
            try? FileManager.default.removeItem(at: raw)
            exportProgress = 1
            lastOutput = output
            message = "MP4 ready · \(Self.size(output)) · audio off"
        } catch {
            try? FileManager.default.removeItem(at: staging)
            message = "MP4 was not saved."
            self.error = "\(error.localizedDescription) The original is preserved under Unfinished; you can retry."
        }
        phase = .idle; compressionTask = nil; refresh(); onChange?(); onFinished?()
    }
    func copy(_ url: URL) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([url as NSURL])
        message = "Copied MP4 file. Paste it into your chat or upload window."
    }
    static func size(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
struct RecordingsView: View {
    @ObservedObject var recorder: RecordingController
    let start: () -> Void
    let startWindow: (SCWindow) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Recordings").font(.title2.weight(.semibold))
                Spacer()
                if recorder.phase == .capturing { Button("Stop recording") { recorder.stop() }.tint(.red) }
                else if recorder.phase == .compressing { Button("Cancel export") { recorder.cancelCompression() } }
                else {
                    Button("Record area…", action: start).disabled(recorder.busy)
                    if #available(macOS 15.0, *) {
                        Button("Record window…") { recorder.choosingWindow = true }.disabled(recorder.busy)
                    }
                }
            }
            HStack {
                Picker("Quality", selection: $recorder.quality) {
                    ForEach(RecordingQuality.allCases) { Text($0.rawValue).tag($0) }
                }.frame(width: 290).disabled(recorder.busy)
                Text("MP4 · \(recorder.quality.fps) fps · No audio").font(.caption).foregroundStyle(.secondary)
            }
            Text(recorder.quality.hint).font(.caption).foregroundStyle(.secondary)
            Text(recorder.message).font(.callout).foregroundStyle(.secondary)
            if recorder.phase == .compressing || recorder.phase == .stopping { ProgressView().controlSize(.small) }
            if let error = recorder.error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            Divider()
            if recorder.files.isEmpty && recorder.unfinished.isEmpty {
                Text("Your clips will appear here. Drag a finished clip into a chat to share it.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(recorder.unfinished, id: \.self) { url in
                            HStack {
                                Text("Unfinished: \(url.lastPathComponent)").lineLimit(1)
                                Spacer()
                                Button("Retry MP4") { recorder.retry(url) }.disabled(recorder.busy)
                                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            }
                        }
                        ForEach(recorder.files, id: \.self) { url in
                            HStack(spacing: 12) {
                                Image(systemName: "film").font(.title2).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                                    Text(RecordingController.size(url)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Play") { NSWorkspace.shared.open(url) }
                                Button("Copy file") { recorder.copy(url) }
                                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }.help("Show in Finder")
                            }.padding(10).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                        }
                    }
                }
            }
            Button("Open recordings folder") { NSWorkspace.shared.open(recorder.directory) }.font(.caption)
        }.padding(20).frame(minWidth: 620, minHeight: 390)
        .sheet(isPresented: $recorder.choosingWindow) {
            if #available(macOS 15.0, *) {
                WindowRecordingPicker(choose: startWindow, cancel: { recorder.choosingWindow = false })
            }
        }
    }
}
