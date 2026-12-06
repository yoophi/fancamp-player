import Foundation

/// AVFoundation이 읽지 못하는 영상(MKV, WebM)을 MP4로 바꿔 가져온다.
///
/// 변환은 이 Mac에 설치된 `ffmpeg`에 맡긴다. 원본은 건드리지 않고 새 파일을 만든다.
/// 영상 코덱이 H.264나 HEVC면 다시 인코딩하지 않고 컨테이너만 바꾸고, 아니면(AV1, VP9 등) HEVC로 다시 인코딩한다.
public struct VideoImporter: Sendable {
    public enum ImportError: Error, LocalizedError {
        case toolNotFound(String)
        case noVideoStream
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .toolNotFound(let name): "\(name)를 찾지 못했습니다. MKV를 가져오려면 ffmpeg가 필요합니다(brew install ffmpeg)."
            case .noVideoStream: "파일에 영상 트랙이 없습니다."
            case .failed(let message): "변환에 실패했습니다: \(message)"
            }
        }
    }

    /// 변환 계획. 무엇을 그대로 복사하고 무엇을 다시 인코딩하는지.
    public struct Plan: Sendable, Equatable {
        public var videoCodec: String
        public var audioCodec: String?
        public var duration: Double
        public var copiesVideo: Bool
        public var copiesAudio: Bool

        public var summary: String {
            copiesVideo ? "컨테이너만 바꿉니다(\(videoCodec))" : "\(videoCodec)를 HEVC로 다시 인코딩합니다"
        }
    }

    /// 변환한 파일을 두는 폴더. 편집 문서가 이 파일을 가리키므로 지워지지 않는 곳에 둔다.
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AutoFanCam/Imports", isDirectory: true)
    }

    /// 변환해야 열 수 있는 파일인지. 확장자로 본다.
    public static func needsImport(_ url: URL) -> Bool {
        ["mkv", "webm"].contains(url.pathExtension.lowercased())
    }

    /// 변환 결과의 위치. 원본의 이름과 크기로 정하므로 같은 원본은 다시 변환하지 않는다.
    public func destination(for source: URL) -> URL {
        let size = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        return directory.appendingPathComponent("\(source.deletingPathExtension().lastPathComponent)-\(size).mp4")
    }

    static func findTool(_ name: String) -> URL? {
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return folders.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// 다시 인코딩하지 않고 MP4에 담을 수 있는 코덱.
    static let copyableVideoCodecs: Set<String> = ["h264", "hevc"]
    static let copyableAudioCodecs: Set<String> = ["aac", "alac", "ac3", "eac3", "mp3"]

    /// `ffprobe`의 JSON 출력에서 계획을 만든다.
    static func plan(fromProbe data: Data) throws -> Plan {
        struct Probe: Decodable {
            struct Stream: Decodable { var codec_type: String?; var codec_name: String? }
            struct Format: Decodable { var duration: String? }
            var streams: [Stream]
            var format: Format?
        }
        let probe = try JSONDecoder().decode(Probe.self, from: data)
        guard let video = probe.streams.first(where: { $0.codec_type == "video" })?.codec_name else { throw ImportError.noVideoStream }
        let audio = probe.streams.first { $0.codec_type == "audio" }?.codec_name
        return Plan(
            videoCodec: video, audioCodec: audio, duration: Double(probe.format?.duration ?? "") ?? 0,
            copiesVideo: copyableVideoCodecs.contains(video), copiesAudio: audio.map(copyableAudioCodecs.contains) ?? true)
    }

    static func arguments(source: URL, output: URL, plan: Plan) -> [String] {
        var arguments = ["-hide_banner", "-loglevel", "error", "-y", "-i", source.path, "-map", "0:v:0", "-map", "0:a:0?", "-sn", "-dn"]
        if plan.copiesVideo {
            arguments += ["-c:v", "copy"]
        } else {
            // 하드웨어 인코더를 쓴다. 프레임 시각은 원본 그대로 둔다.
            arguments += ["-c:v", "hevc_videotoolbox", "-q:v", "58", "-fps_mode", "passthrough"]
        }
        if plan.videoCodec == "hevc" || !plan.copiesVideo { arguments += ["-tag:v", "hvc1"] }
        arguments += plan.copiesAudio ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "256k"]
        return arguments + ["-movflags", "+faststart", "-progress", "pipe:1", "-nostats", "-f", "mp4", output.path]
    }

    public func plan(for source: URL) async throws -> Plan {
        guard let ffprobe = Self.findTool("ffprobe") else { throw ImportError.toolNotFound("ffprobe") }
        let result = try await Self.run(
            ffprobe, ["-v", "error", "-show_entries", "stream=codec_type,codec_name:format=duration", "-of", "json", source.path], onLine: nil)
        return try Self.plan(fromProbe: Data(result.utf8))
    }

    /// 변환한다. 이미 변환한 파일이 있으면 그것을 준다. 취소하면 만들던 파일을 지운다.
    public func importVideo(_ source: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let destination = destination(for: source)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        guard let ffmpeg = Self.findTool("ffmpeg") else { throw ImportError.toolNotFound("ffmpeg") }
        let plan = try await plan(for: source)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)
        do {
            _ = try await Self.run(ffmpeg, Self.arguments(source: source, output: partial, plan: plan)) { line in
                // "out_time_us=1234567" 줄에서 진행률을 구한다.
                guard plan.duration > 0, line.hasPrefix("out_time_us="), let micro = Double(line.dropFirst("out_time_us=".count)) else { return }
                progress(min(max(micro / 1_000_000 / plan.duration, 0), 1))
            }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: partial, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    /// 프로세스를 실행하고 표준 출력을 모아 돌려준다. 작업이 취소되면 프로세스를 끝낸다.
    private static func run(_ tool: URL, _ arguments: [String], onLine: (@Sendable (String) -> Void)?) async throws -> String {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                let collected = Collector()
                output.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    for line in collected.append(data) { onLine?(line) }
                }
                process.terminationHandler = { finished in
                    output.fileHandleForReading.readabilityHandler = nil
                    _ = collected.append(output.fileHandleForReading.readDataToEndOfFile())
                    let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    if finished.terminationReason == .uncaughtSignal {
                        continuation.resume(throwing: CancellationError())
                    } else if finished.terminationStatus != 0 {
                        continuation.resume(throwing: ImportError.failed(message.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300).description))
                    } else {
                        continuation.resume(returning: collected.text)
                    }
                }
                do { try process.run() } catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// 파이프에서 온 조각을 모으고 줄 단위로 나눈다.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var all = Data()
        private var pending = ""

        var text: String { lock.withLock { String(decoding: all, as: UTF8.self) } }

        func append(_ data: Data) -> [String] {
            lock.withLock {
                all.append(data)
                pending += String(decoding: data, as: UTF8.self)
                var lines = pending.components(separatedBy: "\n")
                pending = lines.removeLast()
                return lines
            }
        }
    }
}

/// `VideoImporting` 포트의 구현. 이 Mac의 ffmpeg로 변환한다.
public struct FFmpegVideoImporting: VideoImporting {
    public init() {}

    public func needsImport(_ url: URL) -> Bool { VideoImporter.needsImport(url) }

    public func summary(for source: URL) async -> String? {
        try? await VideoImporter().plan(for: source).summary
    }

    public func importVideo(_ source: URL, into folder: URL?, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await VideoImporter(directory: folder).importVideo(source, progress: progress)
    }
}
