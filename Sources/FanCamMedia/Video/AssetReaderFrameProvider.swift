import AVFoundation
import CoreMedia
import FanCamCore

/// `AVAssetReader`로 영상 트랙을 순서대로 디코딩한다.
///
/// 프레임은 소비자가 요청할 때마다 하나씩 읽는다. 중간 버퍼가 없으므로 소비자가 느리면 읽기도 멈춘다.
public struct AssetReaderFrameProvider: VideoFrameProvider {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func metadata() async throws -> VideoMetadata {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw FanCamMediaError.noVideoTrack(url)
        }
        let (naturalSize, transform, nominalFrameRate, minFrameDuration, formats) = try await video.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .minFrameDuration, .formatDescriptions)
        let duration = try await asset.load(.duration)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var audioCodecs: [String] = []
        for track in audioTracks {
            if let format = try await track.load(.formatDescriptions).first {
                audioCodecs.append(format.mediaSubType.description.trimmingCharacters(in: CharacterSet(charactersIn: "' ")))
            }
        }

        let format = formats.first
        func colorExtension(_ key: CFString) -> String? {
            format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) as? String }
        }
        // 가장 짧은 프레임 간격이 평균 프레임레이트와 다르면 가변 프레임레이트로 본다.
        // 추정일 뿐이며, 프레임의 실제 시각은 프레임마다 PTS로 전달한다.
        let fastestRate = minFrameDuration.isNumeric && minFrameDuration.seconds > 0 ? 1 / minFrameDuration.seconds : Double(nominalFrameRate)
        return VideoMetadata(
            storedSize: PixelSize(width: naturalSize.width, height: naturalSize.height),
            rotation: try VideoRotation(preferredTransform: transform),
            duration: VideoTimestamp(duration) ?? .zero,
            nominalFrameRate: Double(nominalFrameRate),
            isVariableFrameRate: abs(fastestRate - Double(nominalFrameRate)) > 0.5,
            videoCodec: format?.mediaSubType.description.trimmingCharacters(in: CharacterSet(charactersIn: "' ")) ?? "unknown",
            audioTrackCount: audioTracks.count,
            audioCodecs: audioCodecs,
            colorPrimaries: colorExtension(kCMFormatDescriptionExtension_ColorPrimaries),
            transferFunction: colorExtension(kCMFormatDescriptionExtension_TransferFunction),
            yCbCrMatrix: colorExtension(kCMFormatDescriptionExtension_YCbCrMatrix)
        )
    }

    public func frames(in span: TimeSpan? = nil) -> AsyncThrowingStream<PixelBufferFrame, Error> {
        let session = ReadingSession(url: url, span: span)
        return AsyncThrowingStream(unfolding: { try await session.next() })
    }
}

/// 리더와 그 상태를 가진다. 첫 요청 때 리더를 만든다.
private actor ReadingSession {
    private let url: URL
    private let span: TimeSpan?
    private var state: State = .idle

    private enum State {
        case idle
        case reading(Reading)
        case finished
    }

    private struct Reading {
        let reader: AVAssetReader
        let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
        let rotation: VideoRotation
        let displaySize: PixelSize
    }

    init(url: URL, span: TimeSpan?) {
        self.url = url
        self.span = span
    }

    func next() async throws -> PixelBufferFrame? {
        try Task.checkCancellation()
        let reading: Reading
        switch state {
        case .finished: return nil
        case .reading(let current): reading = current
        case .idle:
            reading = try await start()
            state = .reading(reading)
        }

        // 픽셀 버퍼가 없는 샘플(마커 등)은 건너뛴다.
        while let sample = try await reading.provider.next() {
            guard case .pixelBuffer(let pixelBuffer) = sample.content,
                  let timestamp = VideoTimestamp(sample.presentationTimeStamp) else { continue }
            return PixelBufferFrame(
                timestamp: timestamp, pixelBuffer: pixelBuffer,
                orientation: reading.rotation.imageOrientation, displaySize: reading.displaySize)
        }

        state = .finished
        if reading.reader.status == .failed {
            throw FanCamMediaError.readerFailed(reading.reader.error?.localizedDescription ?? "알 수 없는 오류")
        }
        return nil
    }

    private func start() async throws -> Reading {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw FanCamMediaError.noVideoTrack(url)
        }
        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        let rotation = try VideoRotation(preferredTransform: transform)

        let reader = try AVAssetReader(asset: asset)
        if let span { reader.timeRange = span.cmTimeRange }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        // outputProvider(for:)가 출력을 리더에 추가한다. add(_:)를 따로 부르면 예외가 난다.
        let provider = reader.outputProvider(for: output)
        try reader.start()
        return Reading(
            reader: reader, provider: provider, rotation: rotation,
            displaySize: rotation.displaySize(forStored: PixelSize(width: naturalSize.width, height: naturalSize.height)))
    }
}

/// `VideoInspecting` 포트의 구현.
public struct AVVideoInspector: VideoInspecting {
    public init() {}

    public func metadata(of url: URL) async throws -> VideoMetadata {
        try await AssetReaderFrameProvider(url: url).metadata()
    }
}
