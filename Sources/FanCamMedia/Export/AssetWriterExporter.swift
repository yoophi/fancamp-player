import AVFoundation
import Synchronization
import CoreImage
import CoreMedia
import CoreVideo
import FanCamCore

/// 프레임을 읽어 크롭하고 `AVAssetWriter`로 인코딩한다.
///
/// - 원본 프레임의 Presentation Timestamp를 그대로 쓴다(가변 프레임레이트 유지).
/// - 오디오는 다시 인코딩하지 않고 그대로 복사한다.
/// - 임시 파일에 쓰고 끝나면 최종 경로로 옮긴다. 취소하거나 실패하면 임시 파일을 지운다.
public struct AssetWriterExporter: VideoExporter {
    public init() {}

    public func export(
        source: URL, cropPath: CropPath, to destination: URL, configuration: ExportConfiguration
    ) -> AsyncThrowingStream<ExportProgress, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Self.run(source: source, cropPath: cropPath, destination: destination, configuration: configuration) {
                        continuation.yield(.progress($0))
                    }
                    continuation.yield(.finished(destination))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(
        source: URL, cropPath: CropPath, destination: URL, configuration: ExportConfiguration,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard !cropPath.keyframes.isEmpty else { throw FanCamMediaError.emptyCropPath }
        let sourcePath = source.resolvingSymlinksInPath().standardizedFileURL.path
        let destinationPath = destination.resolvingSymlinksInPath().standardizedFileURL.path
        guard sourcePath != destinationPath else { throw FanCamMediaError.destinationIsSource(destination) }
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path), !configuration.overwrite {
            throw FanCamMediaError.destinationExists(destination)
        }

        let fileExtension = configuration.container == .mp4 ? "mp4" : "mov"
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.deletingPathExtension().lastPathComponent).partial-\(UUID().uuidString).\(fileExtension)")
        do {
            try await write(source: source, cropPath: cropPath, to: temporary, configuration: configuration, progress: progress)
            try Task.checkCancellation()
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
        } catch {
            removeLeftovers(of: temporary)
            throw error
        }
        removeLeftovers(of: temporary)
    }

    /// 임시 파일과, 라이터가 그 옆에 만든 작업 파일(임시 파일 이름으로 시작한다)을 지운다.
    /// 읽기와 쓰기가 이만큼(초) 멈춰 있으면 내보내기를 그만둔다.
    private static let stallLimit = 45.0

    private static func removeLeftovers(of temporary: URL) {
        let fileManager = FileManager.default
        let directory = temporary.deletingLastPathComponent()
        let prefix = temporary.lastPathComponent
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(prefix) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static func write(
        source: URL, cropPath: CropPath, to output: URL, configuration: ExportConfiguration,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let sourceAsset = AVURLAsset(url: source)
        guard let sourceVideoTrack = try await sourceAsset.loadTracks(withMediaType: .video).first else {
            throw FanCamMediaError.noVideoTrack(source)
        }
        let sourceAudioTracks = try await sourceAsset.loadTracks(withMediaType: .audio)
        let (naturalSize, transform, formats, timescale) = try await sourceVideoTrack.load(
            .naturalSize, .preferredTransform, .formatDescriptions, .naturalTimeScale)
        var audioHints: [CMFormatDescription?] = []
        for track in sourceAudioTracks { audioHints.append(try await track.load(.formatDescriptions).first) }

        // 범위를 골라 내보낼 때는 그 범위들만 이어 붙인 컴포지션을 읽는다. 원본 파일은 그대로다.
        let asset: AVAsset
        let videoTrack: AVAssetTrack
        let audioTracks: [AVAssetTrack]
        var timeMap: RangeTimeMap?
        if let ranges = configuration.ranges?.filter({ $0.duration > 0 }), !ranges.isEmpty {
            let composition = AVMutableComposition()
            guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw FanCamMediaError.writerFailed("컴포지션 트랙을 만들지 못했다")
            }
            let audios = sourceAudioTracks.compactMap { _ in
                composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            }
            var cursor = CMTime.zero
            var placed: [TimeSpan] = []
            for range in ranges {
                let start = CMTime(seconds: range.start.seconds, preferredTimescale: timescale)
                let timeRange = CMTimeRange(start: start, end: CMTime(seconds: range.end.seconds, preferredTimescale: timescale))
                try video.insertTimeRange(timeRange, of: sourceVideoTrack, at: cursor)
                for (target, track) in zip(audios, sourceAudioTracks) {
                    try target.insertTimeRange(timeRange, of: track, at: cursor)
                }
                cursor = cursor + timeRange.duration
                placed.append(TimeSpan(
                    start: VideoTimestamp(seconds: timeRange.start.seconds, timescale: timescale),
                    end: VideoTimestamp(seconds: timeRange.end.seconds, timescale: timescale)))
            }
            timeMap = RangeTimeMap(ranges: placed)
            asset = composition
            videoTrack = video
            audioTracks = audios
        } else {
            asset = sourceAsset
            videoTrack = sourceVideoTrack
            audioTracks = sourceAudioTracks
        }
        let duration = try await asset.load(.duration)
        let rotation = try VideoRotation(preferredTransform: transform)
        let displaySize = rotation.displaySize(forStored: PixelSize(width: naturalSize.width, height: naturalSize.height))
        let outputSize = configuration.outputSize

        // 읽기
        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        let videoProvider = reader.outputProvider(for: videoOutput)

        // 쓰기
        let writer = try AVAssetWriter(outputURL: output, fileType: configuration.container == .mp4 ? .mp4 : .mov)
        writer.shouldOptimizeForNetworkUse = true
        var videoSettings: [String: any Sendable] = [
            AVVideoCodecKey: configuration.codec == .h264 ? AVVideoCodecType.h264.rawValue : AVVideoCodecType.hevc.rawValue,
            AVVideoWidthKey: Int(outputSize.width),
            AVVideoHeightKey: Int(outputSize.height),
        ]
        if let bitRate = configuration.bitRate {
            videoSettings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: bitRate]
        }
        // 원본의 색 속성을 출력에 그대로 싣는다.
        if let format = formats.first,
           let primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String,
           let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
           let matrix = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String {
            videoSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix,
            ]
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        // 원본 트랙의 타임스케일을 써야 프레임 시각이 반올림 없이 그대로 기록된다.
        videoInput.mediaTimeScale = timescale
        let videoReceiver = writer.inputPixelBufferReceiver(
            for: videoInput,
            pixelBufferAttributes: CVPixelBufferCreationAttributes(
                pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                size: CVImageSize(width: Int(outputSize.width), height: Int(outputSize.height))))

        // 오디오는 압축된 샘플을 그대로 읽어 그대로 쓴다.
        // 영상과 같은 리더로 읽으면 멈춘다. 라이터는 두 트랙의 시간을 맞추려고 앞선 쪽의 쓰기를 기다리게 하는데,
        // 리더는 기다리는 쪽의 버퍼가 차면 다른 쪽 샘플도 내주지 못해 서로 기다리게 된다. 그래서 리더를 따로 둔다.
        let audioReader = try AVAssetReader(asset: asset)
        var audioPumps: [AudioPump] = []
        for (track, hint) in zip(audioTracks, audioHints) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            audioPumps.append(AudioPump(provider: audioReader.outputProvider(for: output), receiver: writer.inputReceiver(for: input)))
        }

        try reader.start()
        if !audioTracks.isEmpty { try audioReader.start() }
        try writer.start()
        writer.startSession(atSourceTime: .zero)

        let videoPump = VideoPump(
            provider: videoProvider, receiver: videoReceiver, cropPath: cropPath, outputSize: outputSize,
            orientation: rotation.imageOrientation, displaySize: displaySize,
            totalSeconds: max(duration.seconds, 0.001), timeMap: timeMap,
            limiter: configuration.maximumFrameRate.map { FrameRateLimiter(maximumFrameRate: $0) }, progress: progress)

        ExportTrace.set("writer", "pumping")
        do {
            ExportTrace.beat()
            try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask { try await videoPump.run(); return true }
                for pump in audioPumps {
                    group.addTask { try await pump.run(); return true }
                }
                // 감시. 읽기와 쓰기가 한동안 한 번도 나아가지 않으면 리더와 라이터를 끊어 기다리던 펌프를 깨우고 오류로 끝낸다.
                // 드물게(앱에서 재생기와 함께 쓸 때 한 번 봤다) AVFoundation이 다음 샘플을 영영 내주지 않아 내보내기가 끝나지 않았다.
                let stalled = StallBreaker(readers: [reader, audioReader], writer: writer)
                group.addTask {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(2))
                        if ExportTrace.secondsSinceBeat > Self.stallLimit {
                            stalled.cancel()
                            throw FanCamMediaError.writerFailed(
                                "내보내기가 \(Int(Self.stallLimit))초 동안 나아가지 않아 그만뒀습니다(\(ExportTrace.summary)). 다시 내보내 보세요")
                        }
                    }
                    return false
                }
                var remaining = 1 + audioPumps.count
                while remaining > 0, let finished = try await group.next() {
                    if finished { remaining -= 1 }
                }
                group.cancelAll()
            }
        } catch {
            // 취소하거나 실패하면 라이터가 쓰던 파일을 닫고 버리게 한다. 그래야 임시 파일을 지울 수 있다.
            // 펌프가 모두 끝난 뒤에만 부른다. 읽는 도중에 다른 스레드에서 리더를 끊으면 죽는다.
            reader.cancelReading()
            audioReader.cancelReading()
            writer.cancelWriting()
            throw error
        }

        for candidate in [reader, audioReader] where candidate.status == .failed {
            throw FanCamMediaError.readerFailed(candidate.error?.localizedDescription ?? "알 수 없는 오류")
        }
        ExportTrace.set("writer", "finishing")
        await writer.finishWriting()
        ExportTrace.set("writer", "finished")
        if writer.status != .completed {
            throw FanCamMediaError.writerFailed(writer.error?.localizedDescription ?? "상태 \(writer.status.rawValue)")
        }
    }
}

/// 멈춘 내보내기를 끊는 데 쓰는 리더와 라이터 묶음.
///
/// 읽기와 쓰기가 한동안 나아가지 않은 것을 확인한 뒤에만 부른다. 그때는 어느 펌프도 리더를 읽고 있지 않다.
private struct StallBreaker: @unchecked Sendable {
    let readers: [AVAssetReader]
    let writer: AVAssetWriter

    func cancel() {
        readers.forEach { $0.cancelReading() }
        writer.cancelWriting()
    }
}

/// 내보내기가 지금 어느 단계에 있는지. 멈춘 것처럼 보일 때 어디서 기다리는지 알아내는 데 쓴다.
public enum ExportTrace {
    private static let stages = Mutex<[String: String]>([:])
    private static let lastBeat = Mutex<ContinuousClock.Instant>(.now)
    static func set(_ key: String, _ value: String) {
        stages.withLock { $0[key] = value }
        beat()
    }
    /// 나아갔다고 표시한다.
    static func beat() { lastBeat.withLock { $0 = .now } }
    static var secondsSinceBeat: Double {
        let elapsed = ContinuousClock.now - lastBeat.withLock { $0 }
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }
    public static var summary: String {
        stages.withLock { $0.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") }
    }
}

/// 영상 프레임을 읽어 크롭하고 쓴다.
private actor VideoPump {
    private let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
    private let receiver: AVAssetWriterInput.PixelBufferReceiver
    private let cropPath: CropPath
    private let outputSize: PixelSize
    private let orientation: CGImagePropertyOrientation
    private let displaySize: PixelSize
    private let totalSeconds: Double
    private let timeMap: RangeTimeMap?
    private var limiter: FrameRateLimiter?
    private let progress: @Sendable (Double) -> Void
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.itur_709)!

    init(
        provider: sending AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>,
        receiver: sending AVAssetWriterInput.PixelBufferReceiver, cropPath: CropPath, outputSize: PixelSize,
        orientation: CGImagePropertyOrientation, displaySize: PixelSize, totalSeconds: Double,
        timeMap: RangeTimeMap?, limiter: FrameRateLimiter?, progress: @escaping @Sendable (Double) -> Void
    ) {
        self.timeMap = timeMap
        self.limiter = limiter
        self.provider = provider
        self.receiver = receiver
        self.cropPath = cropPath
        self.outputSize = outputSize
        self.orientation = orientation
        self.displaySize = displaySize
        self.totalSeconds = totalSeconds
        self.progress = progress
    }

    func run() async throws {
        guard let pool = receiver.pixelBufferPool else {
            throw FanCamMediaError.writerFailed("픽셀 버퍼 풀을 얻지 못했다")
        }
        let bounds = CGRect(x: 0, y: 0, width: outputSize.width, height: outputSize.height)
        var count = 0
        // 중간에 그만두면 이 트랙을 닫는다. 닫지 않으면 라이터가 이 트랙의 다음 샘플을 기다리느라
        // 다른 트랙의 쓰기를 붙잡아 두고, 그 펌프가 끝나지 않아 내보내기 작업이 멈춘다.
        defer { receiver.finish(); ExportTrace.set("video", "closed after \(count) frames") }
        ExportTrace.set("video", "reading")
        while let sample = try await provider.next() {
            try Task.checkCancellation()
            guard case .pixelBuffer(let pixelBuffer) = sample.content,
                  let timestamp = VideoTimestamp(sample.presentationTimeStamp) else { continue }
            ExportTrace.beat()
            if limiter?.keeps(timestamp.seconds) == false { continue }
            // 범위를 이어 붙인 출력이면 이 프레임이 원본의 어느 시각이었는지로 크롭을 찾는다.
            let sourceTime = timeMap.map { VideoTimestamp(seconds: $0.sourceSeconds(forOutput: timestamp.seconds), timescale: 60000) } ?? timestamp
            guard let crop = cropPath.region(at: sourceTime) else { continue }
            let frame = PixelBufferFrame(timestamp: timestamp, pixelBuffer: pixelBuffer, orientation: orientation, displaySize: displaySize)
            let image = CropRenderer.image(for: frame, crop: crop, outputSize: outputSize)

            let target = try pool.makeMutablePixelBuffer()
            target.withUnsafeBuffer { context.render(image, to: $0, bounds: bounds, colorSpace: colorSpace) }
            ExportTrace.set("video", "appending frame \(count) at \(timestamp.seconds)")
            try await receiver.append(CVReadOnlyPixelBuffer(target), with: sample.presentationTimeStamp)
            ExportTrace.set("video", "reading after frame \(count) at \(timestamp.seconds)")

            count += 1
            if count % 30 == 0 { progress(min(1, timestamp.seconds / totalSeconds)) }
        }
        progress(1)
    }
}

/// 오디오 샘플을 그대로 옮긴다.
private actor AudioPump {
    private let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
    private let receiver: AVAssetWriterInput.SampleBufferReceiver

    init(
        provider: sending AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>,
        receiver: sending AVAssetWriterInput.SampleBufferReceiver
    ) {
        self.provider = provider
        self.receiver = receiver
    }

    func run() async throws {
        // 중간에 그만둘 때도 트랙을 닫는다. 이유는 VideoPump와 같다.
        var count = 0
        defer { receiver.finish(); ExportTrace.set("audio", "closed after \(count) samples") }
        ExportTrace.set("audio", "reading")
        while let sample = try await provider.next() {
            try Task.checkCancellation()
            ExportTrace.set("audio", "appending \(count) at \(sample.presentationTimeStamp.seconds)")
            try await receiver.append(sample)
            count += 1
            ExportTrace.set("audio", "reading after \(count)")
        }
    }
}
