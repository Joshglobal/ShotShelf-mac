import AppKit
import AVFoundation

@MainActor enum AgentMedia {
    static func library(_ args: AgentArguments, store: ShotStore?) throws -> [String: Any] {
        guard let store else { throw AgentFailure("LIBRARY_UNAVAILABLE", "Library is unavailable.", "Open the normal app.", 3) }
        guard args.positional.count >= 2 else { throw AgentFailure("INVALID_ARGUMENT", "Specify library list, get or search.", "Run help.", 2) }
        let action = args.positional[1]
        let selection: [Shot]
        switch action {
        case "get":
            try args.only([], count: 3...3)
            guard let id = UUID(uuidString: args.positional[2]), let shot = store.shots.first(where: { $0.id == id }) else { throw AgentFailure("NOT_FOUND", "Capture ID was not found in the library.", "Use the libraryID returned by capture, or list/search IDs.", 5) }
            selection = [shot]
        case "list": try args.only(["--limit", "--offset"], count: 2...2); selection = store.shots
        case "search": try args.only(["--limit", "--offset"], count: 3...3); selection = store.shots.filter { $0.matches(args.positional[2]) }
        default: throw AgentFailure("INVALID_ARGUMENT", "Unknown library command.", "Use list, get or search.", 2)
        }
        guard let limit = Int(args.options["--limit"] ?? "20"), (1...100).contains(limit), let offset = Int(args.options["--offset"] ?? "0"), offset >= 0 else { throw AgentFailure("INVALID_ARGUMENT", "limit must be 1–100 and offset nonnegative.", "Use bounded pagination.", 2) }
        let page = selection.dropFirst(offset).prefix(limit).map { shot -> [String: Any] in
            ["id": shot.id.uuidString, "filename": shot.originalName, "path": store.imageURL(shot).path, "created": ISO8601DateFormatter().string(from: shot.created), "ocrText": shot.text, "ocrComplete": shot.ocrComplete, "tags": shot.tags, "notes": shot.notes, "collections": store.collections.filter { $0.shotIDs.contains(shot.id) }.map { ["id": $0.id.uuidString, "name": $0.name] }]
        }
        return ["ok": true, "captures": page, "total": selection.count, "offset": offset, "nextOffset": offset + page.count < selection.count ? offset + page.count : NSNull()]
    }
    static func frames(_ args: AgentArguments, root: URL, jobID: String) async throws -> [String: Any] {
        try args.only(["--file", "--times", "--contact-sheet"], count: 2...2)
        guard args.positional[1] == "frames", let path = args.options["--file"], path.hasPrefix("/"), let list = args.options["--times"] else { throw AgentFailure("INVALID_ARGUMENT", "video frames requires an absolute --file and comma-separated --times.", "Supply a local video and seconds such as 0,1.5,3.", 2) }
        let pieces = list.split(separator: ",", omittingEmptySubsequences: false)
        let times = pieces.compactMap { Double($0) }
        guard !times.isEmpty, times.count <= 40, times.count == pieces.count, times.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw AgentFailure("INVALID_ARGUMENT", "Supply 1–40 finite, nonnegative timestamps.", "Use seconds separated by commas.", 2) }
        let directory = root.appendingPathComponent("Frames/" + jobID)
        let sheet = args.flags.contains("--contact-sheet")
        let worker = Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw AgentFailure("INVALID_VIDEO", "The video has no finite duration.", "Choose a readable local video.", 7) }
            guard times.allSatisfy({ $0 <= duration }) else { throw AgentFailure("TIMESTAMP_OUT_OF_RANGE", "A timestamp exceeds the video's duration (\(duration) seconds).", "Choose timestamps from zero through the duration.", 2) }
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AgentFailure("INVALID_VIDEO", "No video track.", "Choose a video file.", 7) }
            let fps = try await track.load(.nominalFrameRate)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 2 / Double(max(1, fps)), preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = .zero
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var images: [CGImage] = [], rows: [[String: Any]] = [], labels: [String] = []
            do {
                for (i, requested) in times.enumerated() {
                    try Task.checkCancellation()
                    // At the duration there is no frame; request just inside the final frame.
                    let seek = min(requested, max(0, duration - 0.5 / Double(max(1, fps))))
                    let (image, actual) = try await generator.image(at: CMTime(seconds: seek, preferredTimescale: 60000))
                    var row = try AgentPNG.write(image, to: directory.appendingPathComponent("frame-\(i + 1).png"))
                    row["requestedTimestamp"] = requested; row["actualTimestamp"] = actual.seconds
                    images.append(image); rows.append(row); labels.append(String(format: "%.3f s (requested %.3f s)", actual.seconds, requested))
                }
                var result: [String: Any] = ["ok": true, "status": "completed", "jobID": jobID, "source": path, "duration": duration, "frames": rows]
                if sheet {
                    let image = try contactSheet(images, labels: labels)
                    result["contactSheet"] = try AgentPNG.write(image, to: directory.appendingPathComponent("contact-sheet.png"))
                }
                return result
            } catch { try? FileManager.default.removeItem(at: directory); throw error }
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    // Core Graphics renders real decoded pixels with aspect-fit; no image synthesis or face edits.
    nonisolated static func contactSheet(_ images: [CGImage], labels: [String]) throws -> CGImage {
        let columns = min(3, images.count), cellW = 440, cellH = 300
        let width = columns * cellW, height = ((images.count + columns - 1) / columns) * cellH
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw AppFailure(message: "Cannot create contact sheet.") }
        context.setFillColor(CGColor(gray: 0.12, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (i, image) in images.enumerated() {
            let x = CGFloat(i % columns * cellW), y = CGFloat(height - (i / columns + 1) * cellH)
            let scale = min(420 / CGFloat(image.width), 250 / CGFloat(image.height))
            let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
            context.draw(image, in: CGRect(x: x + (440 - w) / 2, y: y + 40 + (250 - h) / 2, width: w, height: h))
            let text = NSAttributedString(string: "\(i + 1). \(labels[i])", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), .foregroundColor: NSColor.white])
            context.textPosition = CGPoint(x: x + 10, y: y + 14)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        guard let result = context.makeImage() else { throw AppFailure(message: "Cannot finish contact sheet.") }; return result
    }
}
