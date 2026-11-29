import AppKit
import ScreenCaptureKit
import Darwin

@MainActor final class RecordingAutomation {
    let recorder: RecordingController
    let root: URL
    let store: ShotStore?
    let backend: any AgentCaptureBackend
    private var timer: Timer?
    private var lock: Int32 = -1
    private var active = true
    private var ownsLock = false
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var changing = false
    private var session: String?
    private var recordingID: UUID?
    private var cancelled = false
    private var targets: [String: (AgentWindow, Date)] = [:]
    private var inFlight: Set<String> = []
    private let instance = UUID().uuidString
    private var folder: URL { root.appendingPathComponent("Automation") }
    private var ledger: URL { folder.appendingPathComponent("Requests") }
    init(recorder: RecordingController, root: URL, store: ShotStore? = nil, backend: (any AgentCaptureBackend)? = nil) {
        self.recorder = recorder; self.root = root; self.store = store; self.backend = backend ?? NativeAgentCapture()
        do {
            // Only newly created directories get mode 0700. Never chmod existing user directories.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            lock = open(folder.appendingPathComponent("server.lock").path, O_RDWR | O_CREAT, 0o600)
            guard lock >= 0 else { throw AppFailure(message: "Cannot open automation lock.") }
            Task { [weak self] in
                guard let self else { return }
                for _ in 0..<20 {
                    guard self.active else { return }
                    if flock(self.lock, LOCK_EX | LOCK_NB) == 0 {
                        self.ownsLock = true
                        do {
                            // Requests queued while the endpoint was off have no authority in this session.
                            for url in try FileManager.default.contentsOfDirectory(at: self.folder, includingPropertiesForKeys: nil) where url.pathExtension == "request" {
                                try FileManager.default.removeItem(at: url)
                            }
                            try AgentProtocol.data(["schemaVersion": AgentProtocol.schema, "appVersion": AgentProtocol.version, "buildVersion": AgentProtocol.bundleVersion ?? AgentProtocol.version, "instance": self.instance]).write(to: self.folder.appendingPathComponent("server.json"), options: .atomic)
                            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
                            self.timer = timer; RunLoop.main.add(timer, forMode: .common)
                        } catch { FileHandle.standardError.write(Data("ShotShelf endpoint setup failed: \(error.localizedDescription)\n".utf8)) }
                        return
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                FileHandle.standardError.write(Data("ShotShelf automation is already owned by another app instance. Quit duplicate instances.\n".utf8))
            }
        } catch { FileHandle.standardError.write(Data("ShotShelf automation unavailable: \(error.localizedDescription)\n".utf8)) }
    }
    deinit { timer?.invalidate(); if lock >= 0 { close(lock) } }
    func shutdown() {
        active = false
        timer?.invalidate()
        jobs.values.forEach { $0.cancel() }
        if let recordingID, recordingID == recorder.recordingID, recorder.phase == .capturing {
            recorder.stop()
        }
        if ownsLock { try? FileManager.default.removeItem(at: folder.appendingPathComponent("server.json")) }
        if lock >= 0 { close(lock); lock = -1 }
    }

    private func poll() {
        guard active else { return }
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where ["request", "response"].contains(file.pathExtension) {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date().timeIntervalSince(date) > 1200 { try? FileManager.default.removeItem(at: file); continue }
            guard file.pathExtension == "request", let transportID = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
            let data = size < 16384 ? try? Data(contentsOf: file) : nil
            try? FileManager.default.removeItem(at: file)
            guard let data, let request = try? JSONDecoder().decode(AgentRequest.self, from: data), transportID == request.id else {
                let result = AgentProtocol.failure(AgentFailure("REQUEST_REJECTED", "Malformed or oversized request.", "Use the matching CLI and keep requests below 16 KiB.", 2), id: transportID.uuidString)
                try? AgentProtocol.data(result).write(to: folder.appendingPathComponent("\(transportID).response"), options: .atomic)
                continue
            }
            jobs[transportID] = Task {
                defer { jobs.removeValue(forKey: transportID) }
                guard active else { return }
                let result: [String: Any]
                do { result = try await execute(request) }
                catch { result = AgentProtocol.failure(error, id: request.requestID) }
                try? AgentProtocol.data(result).write(to: folder.appendingPathComponent("\(request.id).response"), options: .atomic)
            }
        }
    }
    private func execute(_ request: AgentRequest) async throws -> [String: Any] {
        guard request.schemaVersion == AgentProtocol.schema, request.appVersion == AgentProtocol.version else { throw AgentFailure("VERSION_MISMATCH", "CLI/app protocol versions differ.", "Restart using the matching build.", 3) }
        guard let key = UUID(uuidString: request.requestID)?.uuidString else { throw AgentFailure("INVALID_ARGUMENT", "Invalid request ID.", "Use a UUID.", 2) }
        let file = ledger.appendingPathComponent(key + ".json")
        if let data = try? Data(contentsOf: file), let previous = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            guard previous["arguments"] as? [String] == request.arguments else { throw AgentFailure("IDEMPOTENCY_CONFLICT", "This request ID was used for different arguments.", "Use the original arguments or a new UUID.", 2) }
            if let result = previous["result"] as? [String: Any] {
                if ["start", "stop", "cancel"].contains(request.arguments.first ?? ""), previous["instance"] as? String != instance { throw restartError() }
                return result
            }
            if !inFlight.contains(key) { throw restartError() }
            return AgentProtocol.envelope(["ok": true, "status": "running", "jobID": key, "nextAction": "Inspect request \(key); do not start a second operation."], id: key)
        }
        guard abs(request.created.timeIntervalSinceNow) < 30 else { throw AgentFailure("REQUEST_EXPIRED", "The queued request expired before execution.", "Retry explicitly with the same request ID.", 6) }
        // Queries must not accumulate window titles/OCR/notes in a permanent history.
        if !["capture", "start", "stop", "cancel", "video"].contains(request.arguments.first ?? "") {
            return AgentProtocol.envelope(try await handle(AgentArguments(request.arguments), jobID: key), id: key)
        }
        var receipt: [String: Any] = ["arguments": request.arguments, "instance": instance, "created": ISO8601DateFormatter().string(from: Date())]
        try AgentProtocol.data(receipt).write(to: file, options: .atomic) // commit intent before side effects
        inFlight.insert(key); defer { inFlight.remove(key) }
        let result: [String: Any]
        do { result = AgentProtocol.envelope(try await handle(AgentArguments(request.arguments), jobID: key), id: key) }
        catch { result = AgentProtocol.failure(error, id: key) }
        receipt["result"] = result
        try AgentProtocol.data(receipt).write(to: file, options: .atomic)
        return result
    }
    private func restartError() -> AgentFailure { AgentFailure("APP_RESTARTED", "The request belongs to an interrupted or previous app session.", "Check status and library; inspect Recordings/Unfinished. Do not automatically repeat capture or start.", 6) }
    private func status(_ owner: String? = nil) throws -> [String: Any] {
        var result: [String: Any] = ["ok": true, "phase": String(describing: recorder.phase), "ready": recorder.phase == .capturing && recorder.windowReady, "busy": recorder.busy]
        if let owner {
            try owns(owner)
            result["session"] = owner; result["jobID"] = recordingID?.uuidString
            result["progress"] = recorder.exportProgress
            result["status"] = cancelled ? "cancelled" : (recorder.busy ? "running" : (recorder.error == nil ? "completed" : "error"))
            if let output = recorder.lastOutput { result["path"] = output.path }
            if let error = recorder.error { result["recordingError"] = ["code": cancelled ? "CANCELLED" : "EXPORT_FAILED", "message": error] }
        }
        return result
    }
    private func owns(_ token: String) throws {
        guard session == token, recordingID == recorder.recordingID else { throw AgentFailure("SESSION_NOT_OWNED", "The session token does not own this recording.", "Use the token returned by your start request. Manual recordings and other sessions cannot be controlled.", 5) }
    }
    private func discover(_ args: AgentArguments) async throws -> [String: Any] {
        try args.only(["--app", "--window-id", "--title-contains"], count: 1...1)
        guard !args.options.isEmpty, args.options.values.allSatisfy({ !$0.isEmpty }) else {
            throw AgentFailure("SCOPE_REQUIRED", "Window discovery needs an application, window ID or title filter.", "Use windows --app BUNDLE_ID --title-contains TEXT; do not enumerate unrelated windows.", 2)
        }
        let all = try await backend.windows()
        let matches = try filtered(all, args: args)
        targets = targets.filter { Date().timeIntervalSince($0.value.1) < 300 }
        let items = matches.map { window -> [String: Any] in
            let token = UUID().uuidString; targets[token] = (window, Date())
            var item = window.json; item["targetToken"] = token; return item
        }
        return ["ok": true, "windows": items, "selectionRequired": matches.count > 1, "count": matches.count, "note": "OS windows, not browser tabs. Activate the intended tab yourself and rediscover if its window title changes."]
    }
    func filtered(_ all: [AgentWindow], args: AgentArguments) throws -> [AgentWindow] {
        if let id = args.options["--window-id"], UInt32(id) == nil { throw AgentFailure("INVALID_ARGUMENT", "window-id must be numeric.", "Use an ID from discovery.", 2) }
        return all.filter { w in
            (args.options["--app"].map { w.bundleID == $0 } ?? true) &&
            (args.options["--window-id"].map { String(w.id) == $0 } ?? true) &&
            (args.options["--title-contains"].map { w.title.localizedCaseInsensitiveContains($0) } ?? true)
        }.sorted { $0.id < $1.id }
    }
    private func target(id: UInt32, token: String?) async throws -> AgentWindow {
        guard let token = token, let entry = targets[token], entry.0.id == id else { throw AgentFailure("DISCOVERY_REQUIRED", "No matching discovery token exists for this window.", "Run scoped windows discovery and supply its targetToken.", 5) }
        guard Date().timeIntervalSince(entry.1) < 300 else { throw AgentFailure("STALE_TARGET", "The discovery token expired.", "Rediscover the intended window.", 5) }
        guard let current = try await backend.windows().first(where: { $0.id == id }) else { throw AgentFailure("STALE_TARGET", "The selected window disappeared.", "Rediscover the intended window.", 5) }
        guard current == entry.0 else { throw AgentFailure("TARGET_CHANGED", "The target identity, title or dimensions changed.", "Rediscover and explicitly select again.", 5) }
        return current
    }
    private func handle(_ args: AgentArguments, jobID: String) async throws -> [String: Any] {
        switch args.positional.first {
        case "capabilities", "help": return AgentProtocol.capabilities
        case "doctor":
            try args.only([], count: 1...1)
            guard backend.permission else { throw AgentFailure("SCREEN_PERMISSION_MISSING", "The app and mailbox are responsive, but macOS Screen Recording permission is missing.", "Enable ShotShelf under System Settings → Privacy & Security → Screen Recording. No permission was changed.", 4) }
            if recorder.busy { throw AgentFailure("CAPTURE_IN_PROGRESS", "ShotShelf is already capturing or exporting.", "Inspect status; only the owning session may stop or cancel.", 5) }
            return ["ok": true, "ready": true, "checks": ["mailbox": "accessible", "app": "responsive", "version": "matched", "screenRecording": "granted", "capture": "idle"]]
        case "windows": return try await discover(args)
        case "status": try args.only(["--session"], count: 1...1); return try status(args.options["--session"])
        case "request":
            try args.only([], count: 2...2)
            guard let id = UUID(uuidString: args.positional[1])?.uuidString, let data = try? Data(contentsOf: ledger.appendingPathComponent(id + ".json")), let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AgentFailure("NOT_FOUND", "No request receipt found.", "Check the exact request ID.", 5) }
            if let result = receipt["result"] as? [String: Any] {
                if ["start", "stop", "cancel"].contains((receipt["arguments"] as? [String])?.first ?? ""), receipt["instance"] as? String != instance { throw restartError() }
                var response = result
                response["queriedRequestID"] = id
                response["receipt"] = "recorded"
                return response
            }
            guard inFlight.contains(id) else { throw restartError() }
            return ["ok": true, "status": "running", "jobID": id]
        case "capture":
            try args.only(["--window-id", "--target-token", "--format"], count: 2...2)
            guard args.positional[1] == "window", let id = args.options["--window-id"].flatMap(UInt32.init), let token = args.options["--target-token"], (args.options["--format"] ?? "png") == "png" else { throw AgentFailure("INVALID_ARGUMENT", "Capture requires window, --window-id, --target-token and PNG format.", "Use scoped discovery first.", 2) }
            let selected = try await target(id: id, token: token)
            try Task.checkCancellation()
            let image: CGImage
            do { image = try await backend.image(selected) }
            catch let error as AgentFailure { throw error }
            catch { throw AgentFailure("CAPTURE_FAILED", error.localizedDescription, "Check that the selected window is open, then rediscover it. No display fallback was used.", 7) }
            _ = try await target(id: id, token: token)
            try Task.checkCancellation()
            let directory = root.appendingPathComponent("Captures")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(jobID + ".png")
            var result: [String: Any]
            do { result = try await Task.detached { try AgentPNG.write(image, to: file) }.value }
            catch { throw AgentFailure("OUTPUT_WRITE_FAILED", error.localizedDescription, "Check free space and access to ShotShelf's Captures folder.", 7) }
            if !active {
                try? FileManager.default.removeItem(at: file)
                throw CancellationError()
            }
            result["captureID"] = jobID; result["target"] = selected.json; result["timestamp"] = ISO8601DateFormatter().string(from: Date())
            result["status"] = "completed"; result["ok"] = true
            if let id = store?.ingest(file, announce: false) { result["libraryID"] = id.uuidString }
            try AgentProtocol.data(result).write(to: directory.appendingPathComponent(jobID + ".json"), options: .atomic)
            return result
        case "library": return try AgentMedia.library(args, store: store)
        case "video": return try await AgentMedia.frames(args, root: root, jobID: jobID)
        case "cancel":
            try args.only([], count: 2...2); try owns(args.positional[1])
            guard recorder.busy else { return try status(args.positional[1]) }
            cancelled = true; recorder.cancelRecording()
            return try status(args.positional[1])
        case "start", "stop": break
        default: throw AgentFailure("INVALID_ARGUMENT", "Unknown command.", "Run shotshelf help.", 2)
        }
        guard !changing else { throw AgentFailure("CAPTURE_IN_PROGRESS", "Another recording command is in progress.", "Inspect status before retrying.", 5) }
        changing = true; defer { changing = false }
        guard #available(macOS 15.0, *) else { throw AgentFailure("UNSUPPORTED", "Recording requires macOS 15 or newer.", "Use a supported Mac.", 5) }
        if args.positional.first == "start" {
            try args.only(["--target-token"], count: 2...3)
            guard let id = UInt32(args.positional[1]) else { throw AgentFailure("INVALID_ARGUMENT", "Expected a numeric window ID.", "Run scoped discovery.", 2) }
            let qualities: [String: RecordingQuality] = ["540p": .compact, "720p": .balanced, "1080p": .fullHD, "original": .original]
            guard let quality = qualities[args.positional.count == 3 ? args.positional[2] : "720p"] else { throw AgentFailure("INVALID_ARGUMENT", "Unknown recording quality.", "Use 540p, 720p, 1080p or original.", 2) }
            guard !recorder.busy else { throw AgentFailure("CAPTURE_IN_PROGRESS", "A recording is already active.", "Inspect status.", 5) }
            let selected = try await target(id: id, token: args.options["--target-token"])
            guard let native = backend as? NativeAgentCapture else { throw AgentFailure("UNSUPPORTED", "The fixture backend cannot record real windows.", "Use the native app for live recording.", 5) }
            let window = try await native.resolve(selected)
            try Task.checkCancellation()
            guard !recorder.busy else { throw AgentFailure("CAPTURE_IN_PROGRESS", "A recording started while resolving the target.", "Inspect status.", 5) }
            recorder.quality = quality; cancelled = false; session = UUID().uuidString
            recorder.startWindow(window); recordingID = recorder.recordingID
            let deadline = Date().addingTimeInterval(25)
            while recordingID == recorder.recordingID && recorder.busy && !recorder.windowReady && Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
            guard recordingID == recorder.recordingID, recorder.phase == .capturing, recorder.windowReady else {
                if recordingID == recorder.recordingID && recorder.phase == .capturing { recorder.cancelRecording() }
                throw AgentFailure("CAPTURE_START_FAILED", recorder.error ?? "Capture did not become ready; stop requested.", "Inspect status before starting another recording.", 6)
            }
            return try status(session)
        }
        try args.only(["--async"], count: 2...2)
        let token = args.positional[1]; try owns(token)
        if recorder.phase == .capturing { recorder.stop() }
        if args.flags.contains("--async") { return try status(token) }
        let deadline = Date().addingTimeInterval(940)
        while recordingID == recorder.recordingID && recorder.busy && Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        try owns(token)
        guard !recorder.busy else { throw AgentFailure("EXPORT_TIMEOUT", "Export is still running.", "Inspect status --session TOKEN or cancel TOKEN.", 6) }
        guard !cancelled else { throw AgentFailure("CANCELLED", "Recording/export was cancelled. Raw input is preserved.", "Inspect Recordings/Unfinished if recovery is needed.", 7) }
        guard recorder.error == nil, let output = recorder.lastOutput else { throw AgentFailure("EXPORT_FAILED", recorder.error ?? "No MP4 produced.", "Inspect Recordings/Unfinished; retry using the app.", 7) }
        return ["ok": true, "session": token, "jobID": recordingID!.uuidString, "phase": "idle", "status": "completed", "path": output.path]
    }
}
