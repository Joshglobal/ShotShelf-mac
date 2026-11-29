import AppKit
import Darwin

struct AgentFailure: Error, LocalizedError {
    let code: String
    let message: String
    let nextAction: String
    let exit: Int32
    init(_ code: String, _ message: String, _ next: String, _ exit: Int32 = 1) {
        self.code = code; self.message = message; nextAction = next; self.exit = exit
    }
    var errorDescription: String? { message }
    var json: [String: Any] { ["code": code, "message": message, "nextAction": nextAction, "exitCode": exit] }
}
enum AgentProtocol {
    static let schema = 2
    // Kept on the existing mailbox handshake for compatibility with older launchers.
    static let version = "0.2.0"
    static let bundleVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    static func data(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data() }
    static func envelope(_ result: [String: Any], id: String) -> [String: Any] {
        var result = result; result["schemaVersion"] = schema; result["appVersion"] = bundleVersion ?? version; result["requestID"] = id
        return result
    }
    static func failure(_ error: Error, id: String) -> [String: Any] {
        let e = error as? AgentFailure ?? AgentFailure("INTERNAL_ERROR", error.localizedDescription, "Inspect status; retry only after checking the result.")
        return envelope(["ok": false, "error": e.json], id: id)
    }
    static var capabilities: [String: Any] {
        ["ok": true, "commands": ["capabilities", "doctor", "connect", "windows", "capture window", "start", "status", "stop", "cancel", "request", "library list", "library get", "library search", "video frames"],
         "capture": ["format": "png", "minimumMacOS": 14, "windowOnly": true, "requiresDiscovery": true, "targetTokenLifetimeSeconds": 300],
         "recording": ["minimumMacOS": 15, "qualities": ["540p", "720p", "1080p", "original"], "audio": false],
         "transport": "same-user local mailbox", "uploads": false,
         "usage": ["shotshelf doctor", "shotshelf connect", "shotshelf windows --app BUNDLE_ID --title-contains TEXT", "shotshelf capture window --window-id ID --target-token TOKEN --format png", "shotshelf start ID 1080p --target-token TOKEN", "shotshelf stop SESSION --async", "shotshelf status --session SESSION", "shotshelf cancel SESSION", "shotshelf request REQUEST_UUID"]]
    }
}
struct AgentArguments {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []
    init(_ args: [String]) throws {
        let boolean: Set<String> = ["--json", "--async", "--contact-sheet"]
        let valued: Set<String> = ["--app", "--window-id", "--title-contains", "--target-token", "--format", "--request-id", "--session", "--limit", "--offset", "--file", "--times"]
        var i = 0
        while i < args.count {
            let arg = args[i]
            if boolean.contains(arg) { flags.insert(arg) }
            else if valued.contains(arg) {
                guard options[arg] == nil, i + 1 < args.count else { throw AgentFailure("INVALID_ARGUMENT", "Missing or duplicate option: \(arg)", "Run shotshelf help.", 2) }
                i += 1; options[arg] = args[i]
            } else if arg.hasPrefix("--") { throw AgentFailure("INVALID_ARGUMENT", "Unknown option: \(arg)", "Run shotshelf help.", 2) }
            else { positional.append(arg) }
            i += 1
        }
    }
    func only(_ allowed: Set<String>, count: ClosedRange<Int>) throws {
        guard count.contains(positional.count), Set(options.keys).subtracting(allowed).isEmpty,
              flags.subtracting(["--json"]).isSubset(of: allowed) else {
            throw AgentFailure("INVALID_ARGUMENT", "Unexpected arguments for this command.", "Run shotshelf help.", 2)
        }
    }
}
struct AgentRequest: Codable {
    let id: UUID // transport attempt
    let requestID: String // stable idempotency key
    let arguments: [String]
    let created: Date
    let schemaVersion: Int
    let appVersion: String
}

enum RecordingCLI {
    @MainActor static func run(_ raw: [String]) -> Int32 {
        var requestID = UUID().uuidString
        do {
            let parsed = try AgentArguments(raw)
            if let supplied = parsed.options["--request-id"] {
                guard let uuid = UUID(uuidString: supplied) else { throw AgentFailure("INVALID_ARGUMENT", "request-id must be a UUID.", "Generate a UUID once and reuse it for retries.", 2) }
                requestID = uuid.uuidString
            }
            var args = raw
            if let index = args.firstIndex(of: "--request-id") { args.removeSubrange(index...index+1) }
            args.removeAll { $0 == "--json" }
            let command = parsed.positional.first ?? "help"
            if ["help", "capabilities"].contains(command) {
                return printResult(AgentProtocol.envelope(AgentProtocol.capabilities, id: requestID))
            }
            if command == "connect" || command == "launch" {
                let app = Bundle.main.bundleURL
                guard app.pathExtension == "app", NSWorkspace.shared.open(app) else { throw AgentFailure("LAUNCH_FAILED", "Could not open this ShotShelf bundle.", "Open ShotShelf.app in Finder, then run doctor.", 3) }
                args = ["doctor"]
                Thread.sleep(forTimeInterval: 1)
            }
            let root = ProcessInfo.processInfo.environment["SHOTSHELF_DATA_DIR"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ShotShelf")
            let folder = root.appendingPathComponent("Automation")
            var info = stat()
            if lstat(folder.path, &info) != 0 {
                if errno == ENOENT { throw offlineError() }
                throw mailboxError()
            }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { throw mailboxError() }
            let probe = folder.appendingPathComponent("\(UUID()).probe")
            do { try Data().write(to: probe, options: .withoutOverwriting); try FileManager.default.removeItem(at: probe) }
            catch { throw mailboxError() }
            let lock = open(folder.appendingPathComponent("server.lock").path, O_RDWR)
            guard lock >= 0 else { throw mailboxError() }
            defer { close(lock) }
            if flock(lock, LOCK_EX | LOCK_NB) == 0 {
                flock(lock, LOCK_UN)
                throw offlineError()
            }
            guard let descriptor = try? Data(contentsOf: folder.appendingPathComponent("server.json")),
                  let server = try? JSONSerialization.jsonObject(with: descriptor) as? [String: Any],
                  server["schemaVersion"] as? Int == AgentProtocol.schema, server["appVersion"] as? String == AgentProtocol.version else {
                throw AgentFailure("VERSION_MISMATCH", "CLI and running app use different versions.", "Quit ShotShelf and run shotshelf connect using the matching launcher.", 3)
            }
            if let runningVersion = server["buildVersion"] as? String,
               let localVersion = AgentProtocol.bundleVersion, runningVersion != localVersion {
                throw AgentFailure("VERSION_MISMATCH", "The running app is version " + runningVersion + " and the CLI is " + localVersion + ".", "Quit ShotShelf and reconnect using the matching build.", 3)
            }
            let request = AgentRequest(id: UUID(), requestID: requestID, arguments: args, created: Date(), schemaVersion: AgentProtocol.schema, appVersion: AgentProtocol.version)
            let input = folder.appendingPathComponent("\(request.id).request"), output = folder.appendingPathComponent("\(request.id).response")
            defer { try? FileManager.default.removeItem(at: input); try? FileManager.default.removeItem(at: output) }
            do { try JSONEncoder().encode(request).write(to: input, options: .atomic) } catch { throw mailboxError() }
            let timeout: Double = args.first == "doctor" ? 5 : (args.first == "stop" && !args.contains("--async") ? 960 : 40)
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let data = try? Data(contentsOf: output), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return printResult(value) }
                Thread.sleep(forTimeInterval: 0.1)
            }
            throw AgentFailure(args.first == "doctor" ? "APP_UNRESPONSIVE" : "REQUEST_TIMEOUT", "ShotShelf did not respond before the deadline. The operation may still be running.", "Run doctor, then request \(requestID). Retry only with the same request ID.", 6)
        } catch { return printResult(AgentProtocol.failure(error, id: requestID)) }
    }
    @MainActor private static func offlineError() -> AgentFailure {
        if ProcessInfo.processInfo.environment["SHOTSHELF_DATA_DIR"] == nil,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: "local.shotshelf.app").first(where: { $0.processIdentifier != getpid() }) {
            let version = running.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
            if let version, let localVersion = AgentProtocol.bundleVersion, version != localVersion { return AgentFailure("VERSION_MISMATCH", "A different ShotShelf build is running and its endpoint is unavailable.", "Quit it and run shotshelf connect from this build.", 3) }
            if !UserDefaults.standard.bool(forKey: AppDelegate.agentAccessKey) {
                return AgentFailure("AGENT_ACCESS_DISABLED", "Local agent access is off.", "Enable Allow local agent access in ShotShelf Settings if you want to use the CLI.", 4)
            }
            return AgentFailure("APP_UNRESPONSIVE", "ShotShelf is running but its automation endpoint is unavailable.", "Quit duplicate instances and reopen ShotShelf, then run doctor.", 6)
        }
        return AgentFailure("APP_NOT_RUNNING", "ShotShelf's automation server is not running.", "Run shotshelf connect.", 3)
    }
    private static func mailboxError() -> AgentFailure {
        AgentFailure("MAILBOX_INACCESSIBLE", "This process cannot access the local automation mailbox.", "Grant this execution environment local access to ~/Library/Application Support/ShotShelf/Automation. This is separate from macOS Screen Recording permission; no permissions were changed.", 4)
    }
    private static func printResult(_ value: [String: Any]) -> Int32 {
        print(String(decoding: AgentProtocol.data(value), as: UTF8.self))
        return value["ok"] as? Bool == true ? 0 : ((value["error"] as? [String: Any])?["exitCode"] as? NSNumber)?.int32Value ?? 1
    }
}
