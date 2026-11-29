import AppKit

struct AppFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum ClaudeBridge {
    static var executable: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [UserDefaults.standard.string(forKey: "claudePath") ?? "", "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"].first { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }
    }
    static func ask(image: URL, prompt: String) throws -> String {
        guard let binary = executable else { throw AppFailure(message: "Install Claude Code and run ‘claude auth login’ in Terminal, then try again. Its path can be set in Settings.") }
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1568, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { throw AppFailure(message: "The selected image could not be opened.") }
        let rep = NSBitmapImageRep(cgImage: thumbnail)
        guard var encoded = rep.representation(using: .png, properties: [:]) else { throw AppFailure(message: "Could not encode the image.") }
        var mediaType = "image/png"
        if encoded.count > 3_500_000 {
            guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { throw AppFailure(message: "Could not compress the image.") }
            encoded = jpeg; mediaType = "image/jpeg"
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "image", "source": ["type": "base64", "media_type": mediaType, "data": encoded.base64EncodedString()]], ["type": "text", "text": prompt]]]]
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("shotshelf-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let input = temp.appendingPathComponent("input.jsonl"), output = temp.appendingPathComponent("output.jsonl"), errors = temp.appendingPathComponent("error.txt")
        var payload = try JSONSerialization.data(withJSONObject: message); payload.append(10)
        try payload.write(to: input)
        FileManager.default.createFile(atPath: output.path, contents: nil)
        FileManager.default.createFile(atPath: errors.path, contents: nil)
        let stdin = try FileHandle(forReadingFrom: input), stdout = try FileHandle(forWritingTo: output), stderr = try FileHandle(forWritingTo: errors)
        defer { try? stdin.close(); try? stdout.close(); try? stderr.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.currentDirectoryURL = temp
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--tools", "", "--disable-slash-commands", "--no-session-persistence", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--setting-sources", "", "--settings", "{\"disableAllHooks\":true}"]
        var environment = ProcessInfo.processInfo.environment
        for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL"] { environment.removeValue(forKey: key) }
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
        environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        process.environment = environment
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + 180) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 3) == .timedOut { kill(process.processIdentifier, SIGKILL); _ = done.wait(timeout: .now() + 3) }
            throw AppFailure(message: "Claude took too long. Please try again.")
        }
        do { return try parse(String(contentsOf: output, encoding: .utf8), exitCode: process.terminationStatus) }
        catch {
            let diagnostic = ((try? String(contentsOf: errors, encoding: .utf8)) ?? "").split(separator: "\n").suffix(4).joined(separator: "\n")
            if !diagnostic.isEmpty { throw AppFailure(message: "Claude could not complete the request:\n" + diagnostic) }
            throw error
        }
    }
    static func parse(_ output: String, exitCode: Int32) throws -> String {
        for line in output.split(separator: "\n").reversed() {
            guard let data = String(line).data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["type"] as? String == "result" else { continue }
            let result = obj["result"] as? String ?? ""
            if obj["is_error"] as? Bool == true || exitCode != 0 { throw AppFailure(message: result.isEmpty ? "Claude could not answer. Check your sign-in and usage limit in Terminal with ‘claude’." : result) }
            if !result.isEmpty { return result }
        }
        throw AppFailure(message: "Claude returned no answer. Run ‘claude auth login’ in Terminal and try again.")
    }
}
