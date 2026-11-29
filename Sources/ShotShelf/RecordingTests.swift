import AppKit
import AVFoundation

@MainActor enum RecordingTests {
    static func check(_ value: Bool, _ name: String) {
        guard value else { fputs("FAIL: \(name)\n", stderr); exit(1) }
        print("PASS: \(name)")
    }
    static func run() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShotShelf-video-test-\(UUID().uuidString)")
        do {
            if #available(macOS 15.0, *) {
                check(WindowCapture.pixelSize(rect: CGRect(x: 0, y: 0, width: 801, height: 601), scale: 2) == CGSize(width: 1602, height: 1202), "window capture preserves Retina pixels")
                check(WindowCapture.pixelSize(rect: CGRect(x: 0, y: 0, width: 801, height: 601), scale: 1) == CGSize(width: 800, height: 600), "window capture rounds odd dimensions for H.264")
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let source = root.appendingPathComponent("generated.mov")
            let writer = try AVAssetWriter(outputURL: source, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 2560, AVVideoHeightKey: 1440])
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 2560, kCVPixelBufferHeightKey as String: 1440])
            writer.add(input)
            check(writer.startWriting(), "synthetic video encoder starts")
            writer.startSession(atSourceTime: .zero)
            for i in 0..<60 {
                while !input.isReadyForMoreMediaData {
                    if writer.status == .failed { throw writer.error ?? AppFailure(message: "Fixture encoder failed") }
                    try await Task.sleep(nanoseconds: 1_000_000)
                }
                var pixel: CVPixelBuffer?
                check(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel) == kCVReturnSuccess, "fixture frame \(i)")
                let buffer = pixel!
                CVPixelBufferLockBaseAddress(buffer, [])
                memset(CVPixelBufferGetBaseAddress(buffer), Int32(40 + i), CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
                CVPixelBufferUnlockBaseAddress(buffer, [])
                check(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: 30)), "encode fixture frame \(i)")
            }
            writer.endSession(atSourceTime: CMTime(value: 2, timescale: 1)); input.markAsFinished()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in writer.finishWriting { c.resume() } }
            check(writer.status == .completed, "synthetic source finalized")
            for quality in RecordingQuality.allCases {
                let target = root.appendingPathComponent("\(quality.id).mp4")
                try await VideoCompressor.export(source: source, destination: target, quality: quality)
                let asset = AVURLAsset(url: target)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                check(tracks.count == 1, "\(quality.id) has video")
                let audio = try await asset.loadTracks(withMediaType: .audio)
                check(audio.isEmpty, "\(quality.id) has no audio")
                let size = try await tracks[0].load(.naturalSize)
                let expected: CGSize
                switch quality {
                case .compact: expected = CGSize(width: 960, height: 540)
                case .balanced: expected = CGSize(width: 1280, height: 720)
                case .fullHD: expected = CGSize(width: 1920, height: 1080)
                case .original: expected = CGSize(width: 2560, height: 1440)
                }
                check(size == expected, "\(quality.id) exact dimensions: \(size)")
                let fps = try await tracks[0].load(.nominalFrameRate)
                check(abs(fps - Float(quality.fps)) < 0.1, "\(quality.id) frame rate: \(fps)")
                let duration = try await asset.load(.duration)
                check(abs(duration.seconds - 2) < 0.15, "\(quality.id) duration preserved")
                let formats = try await tracks[0].load(.formatDescriptions)
                check(formats.contains { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 }, "\(quality.id) uses H.264")
                print("OUTPUT: \(RecordingController.size(target)) for two synthetic seconds")
            }
            let frameArgs = try AgentArguments(["video", "frames", "--file", source.path, "--times", "0,0.001,1.999,2", "--contact-sheet"])
            let frames = try await AgentMedia.frames(frameArgs, root: root, jobID: "test-frames")
            let rows = frames["frames"] as! [[String: Any]]
            check(rows.count == 4, "frame extraction includes all requested boundary timestamps")
            check(rows.allSatisfy { ($0["actualTimestamp"] as! Double) >= 0 && ($0["actualTimestamp"] as! Double) < 2 }, "actual frame times are inside the video")
            check(rows.allSatisfy { ($0["width"] as! Int) == 2560 && ($0["height"] as! Int) == 1440 }, "decoded frames preserve dimensions")
            check(frames["contactSheet"] != nil, "labelled contact sheet written")
            do {
                _ = try await AgentMedia.frames(AgentArguments(["video", "frames", "--file", source.path, "--times", "2.01"]), root: root, jobID: "bad-time")
                check(false, "out of range frame timestamp rejected")
            } catch { check((error as? AgentFailure)?.code == "TIMESTAMP_OUT_OF_RANGE", "out of range frame timestamp rejected") }
            let cancelTarget = root.appendingPathComponent("cancelled.mp4")
            let task = Task { try await VideoCompressor.export(source: source, destination: cancelTarget, quality: .original) }
            task.cancel()
            do { try await task.value; check(false, "cancelled export rejected") }
            catch { check(!FileManager.default.fileExists(atPath: cancelTarget.path), "cancelled export leaves no finished MP4") }
            let bad = root.appendingPathComponent("broken.mov"); try Data("invalid".utf8).write(to: bad)
            do {
                try await VideoCompressor.export(source: bad, destination: root.appendingPathComponent("bad.mp4"), quality: .balanced)
                check(false, "invalid recording rejected")
            } catch { check(FileManager.default.fileExists(atPath: bad.path), "invalid recording preserved for recovery") }
            print("PASS: recording export checks complete. No screen or microphone was captured.")
        } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
    }
}
