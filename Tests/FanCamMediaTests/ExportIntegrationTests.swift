import AVFoundation
import FanCamCore
import Foundation
import Testing
@testable import FanCamMedia

/// 실제 파일로 내보내기를 끝까지 돌린다. 시험 영상은 ffmpeg로 만든다. ffmpeg가 없으면 건너뛴다.
@Suite(.enabled(if: VideoImporter.findTool("ffmpeg") != nil), .serialized)
struct ExportIntegrationTests {
    private static let size = PixelSize(width: 640, height: 360)

    /// 3초, 30fps, 640x360 영상과 사인파 오디오.
    private func makeClip() throws -> (folder: URL, clip: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fancam-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = folder.appendingPathComponent("clip.mp4")
        let process = Process()
        process.executableURL = VideoImporter.findTool("ffmpeg")
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=3",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=3", "-c:v", "h264_videotoolbox", "-b:v", "2M", "-c:a", "aac", "-shortest", clip.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return (folder, clip)
    }

    private var cropPath: CropPath {
        // 왼쪽에서 오른쪽으로 움직이는 9:16 크롭.
        CropPath(sourceSize: Self.size, keyframes: [
            CropKeyframe(timestamp: VideoTimestamp(seconds: 0), region: PixelRect(x: 0, y: 0, width: 202, height: 360)),
            CropKeyframe(timestamp: VideoTimestamp(seconds: 3), region: PixelRect(x: 400, y: 0, width: 202, height: 360)),
        ])
    }

    private func export(_ clip: URL, to destination: URL, _ configuration: ExportConfiguration) async throws {
        for try await _ in AssetWriterExporter().export(source: clip, cropPath: cropPath, to: destination, configuration: configuration) {}
    }

    private func describe(_ url: URL) async throws -> (video: CMTimeRange, audio: CMTimeRange?, frames: Int, size: CGSize) {
        let asset = AVURLAsset(url: url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { if CMSampleBufferGetNumSamples(sample) > 0 { frames += 1 } }
        return (try await video.load(.timeRange), try await audio?.load(.timeRange), frames, try await video.load(.naturalSize))
    }

    private var configuration: ExportConfiguration {
        ExportConfiguration(outputSize: PixelSize(width: 202, height: 360))
    }

    @Test func keepsLengthFrameCountAndAudio() async throws {
        let (folder, clip) = try makeClip()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("out.mp4")
        try await export(clip, to: destination, configuration)
        let source = try await describe(clip), result = try await describe(destination)
        #expect(result.frames == source.frames)
        #expect(result.size == CGSize(width: 202, height: 360))
        // 영상 길이 차이는 한 프레임 이하, 오디오는 시작과 길이가 같다.
        #expect(abs(result.video.duration.seconds - source.video.duration.seconds) <= 1.0 / 30 + 1e-6)
        let sourceAudio = try #require(source.audio), resultAudio = try #require(result.audio)
        #expect(abs(resultAudio.start.seconds - sourceAudio.start.seconds) < 1e-3)
        #expect(abs(resultAudio.duration.seconds - sourceAudio.duration.seconds) < 1e-3)
        // 임시 파일이 남지 않는다.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["clip.mp4", "out.mp4"])
    }

    @Test func rangesAreCutAndJoined() async throws {
        let (folder, clip) = try makeClip()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("out.mp4")
        var configuration = configuration
        configuration.ranges = [
            TimeSpan(start: VideoTimestamp(seconds: 0.5), end: VideoTimestamp(seconds: 1.5)),
            TimeSpan(start: VideoTimestamp(seconds: 2.0), end: VideoTimestamp(seconds: 2.5)),
        ]
        try await export(clip, to: destination, configuration)
        let result = try await describe(destination)
        #expect(abs(result.video.duration.seconds - 1.5) <= 2.0 / 30)
        #expect(abs(result.frames - 45) <= 2)
        let audio = try #require(result.audio)
        #expect(abs(audio.duration.seconds - 1.5) <= 0.1)
    }

    @Test func frameRateLimitHalvesFrames() async throws {
        let (folder, clip) = try makeClip()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("out.mp4")
        var configuration = configuration
        configuration.maximumFrameRate = 15
        try await export(clip, to: destination, configuration)
        let source = try await describe(clip), result = try await describe(destination)
        #expect(abs(result.frames - source.frames / 2) <= 1)
        #expect(abs(result.video.duration.seconds - source.video.duration.seconds) <= 2.0 / 30)
    }

    @Test func cancellingLeavesNoFiles() async throws {
        let (folder, clip) = try makeClip()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("out.mp4")
        let configuration = ExportConfiguration(outputSize: PixelSize(width: 1214, height: 2160))
        let task = Task {
            for try await _ in AssetWriterExporter().export(source: clip, cropPath: cropPath, to: destination, configuration: configuration) {}
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        _ = await task.result
        // 취소가 내보내기보다 늦었으면 결과 파일이 있다. 어느 쪽이든 임시 파일은 없어야 한다.
        // 정리는 취소를 알린 뒤에 내보내기 작업 안에서 일어나므로 잠깐 기다린다.
        var names: [String] = []
        for _ in 0..<40 {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != "clip.mp4" && $0 != "out.mp4" }
            if names.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(names.isEmpty, "남은 파일: \(names)")
    }

    /// 저장소의 4K 시험 영상. 없으면 이 영상을 쓰는 테스트는 건너뛴다.
    private static let realVideo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestVideos/rescene-with-fullcam-4k.mp4")

    /// 내보내는 도중에 취소해도 작업이 끝나고 임시 파일이 남지 않는다.
    ///
    /// 영상 펌프가 멈춘 뒤 오디오 펌프가 라이터를 기다리며 서 있어서, 내보내기 작업이 끝나지 않고
    /// 임시 파일이 남던 문제의 회귀 테스트다. 고치기 전에는 이 영상에서 세 번에 한 번쯤 일어났다.
    /// 합성한 짧은 영상으로는 일어나지 않아 실제 영상을 쓴다.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: realVideo.path)))
    func cancellingMidwayEndsAndLeavesNoFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fancam-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = CropPath(sourceSize: PixelSize(width: 3840, height: 2160), keyframes: [
            CropKeyframe(timestamp: VideoTimestamp(seconds: 0), region: PixelRect(x: 0, y: 0, width: 1214, height: 2160)),
            CropKeyframe(timestamp: VideoTimestamp(seconds: 200), region: PixelRect(x: 2000, y: 0, width: 1214, height: 2160)),
        ])
        let destination = folder.appendingPathComponent("out.mp4")
        let configuration = ExportConfiguration(outputSize: PixelSize(width: 720, height: 1280))
        for _ in 0..<3 {
            let task = Task {
                for try await _ in AssetWriterExporter().export(source: Self.realVideo, cropPath: path, to: destination, configuration: configuration) {}
            }
            try await Task.sleep(for: .seconds(3))
            task.cancel()
            _ = await task.result
            var names: [String] = []
            for _ in 0..<60 {
                names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                if names.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(names.isEmpty, "남은 파일: \(names)")
            for name in names { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
    }

    /// 내보내기가 멈추면 감시가 끊고 오류로 끝낸다. 오디오 펌프를 일부러 멈춰, 라이터가 오디오를 기다리느라
    /// 영상 쓰기도 멈추는 실제 멈춤을 만든다. 감시가 없으면 이 내보내기는 20초 안에 끝나지 않는다.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: realVideo.path)))
    func stalledExportIsStoppedByWatchdog() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fancam-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = CropPath(sourceSize: PixelSize(width: 3840, height: 2160), keyframes: [
            CropKeyframe(timestamp: VideoTimestamp(seconds: 0), region: PixelRect(x: 0, y: 0, width: 1214, height: 2160)),
            CropKeyframe(timestamp: VideoTimestamp(seconds: 200), region: PixelRect(x: 2000, y: 0, width: 1214, height: 2160)),
        ])
        ExportTestHooks.stallLimit.withLock { $0 = 4 }
        ExportTestHooks.stallAudioAfter.withLock { $0 = 20 }
        defer {
            ExportTestHooks.stallLimit.withLock { $0 = 45 }
            ExportTestHooks.stallAudioAfter.withLock { $0 = nil }
        }
        let started = ContinuousClock.now
        var message = ""
        do {
            for try await _ in AssetWriterExporter().export(
                source: Self.realVideo, cropPath: path, to: folder.appendingPathComponent("out.mp4"),
                configuration: ExportConfiguration(outputSize: PixelSize(width: 720, height: 1280))) {}
            Issue.record("멈춘 내보내기가 오류 없이 끝났다")
        } catch {
            message = error.localizedDescription
        }
        let seconds = (ContinuousClock.now - started).components.seconds
        print("감시: \(seconds)초 뒤 끝남, 오류: \(message)")
        #expect(message.contains("나아가지 않아"), "오류: \(message)")
        #expect(message.contains("3번"), "오류: \(message)")
        #expect(seconds < 30, "세 번 해 보고 그만두기까지 \(seconds)초 걸렸다")
        var names: [String] = []
        for _ in 0..<60 {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            if names.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(names.isEmpty, "남은 파일: \(names)")
    }

    /// 한 번 멈춘 내보내기는 다시 해서 끝낸다.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: realVideo.path)))
    func stalledExportIsRetried() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fancam-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = CropPath(sourceSize: PixelSize(width: 3840, height: 2160), keyframes: [
            CropKeyframe(timestamp: VideoTimestamp(seconds: 0), region: PixelRect(x: 0, y: 0, width: 1214, height: 2160)),
            CropKeyframe(timestamp: VideoTimestamp(seconds: 200), region: PixelRect(x: 2000, y: 0, width: 1214, height: 2160)),
        ])
        ExportTestHooks.stallLimit.withLock { $0 = 4 }
        ExportTestHooks.stallAudioAfter.withLock { $0 = 20 }
        ExportTestHooks.stallTimes.withLock { $0 = 1 }
        defer {
            ExportTestHooks.stallLimit.withLock { $0 = 45 }
            ExportTestHooks.stallAudioAfter.withLock { $0 = nil }
            ExportTestHooks.stallTimes.withLock { $0 = .max }
        }
        var configuration = ExportConfiguration(outputSize: PixelSize(width: 720, height: 1280))
        configuration.ranges = [TimeSpan(start: VideoTimestamp(seconds: 10), end: VideoTimestamp(seconds: 14))]
        let destination = folder.appendingPathComponent("out.mp4")
        for try await _ in AssetWriterExporter().export(source: Self.realVideo, cropPath: path, to: destination, configuration: configuration) {}
        #expect(ExportTestHooks.stallTimes.withLock { $0 } == 0, "멈춤이 일어나지 않았다")
        let duration = try await AVURLAsset(url: destination).load(.duration).seconds
        #expect(abs(duration - 4) < 0.2, "길이 \(duration)초")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["out.mp4"])
    }

    @Test func refusesToOverwriteSourceOrExistingFile() async throws {
        let (folder, clip) = try makeClip()
        defer { try? FileManager.default.removeItem(at: folder) }
        var overwriting = configuration
        overwriting.overwrite = true
        await #expect(throws: (any Error).self) { try await export(clip, to: clip, overwriting) }
        let existing = folder.appendingPathComponent("existing.mp4")
        try Data("keep".utf8).write(to: existing)
        await #expect(throws: (any Error).self) { try await export(clip, to: existing, configuration) }
        #expect(try Data(contentsOf: existing) == Data("keep".utf8))
    }
}
