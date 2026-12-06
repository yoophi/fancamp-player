import Foundation

/// 프레임 하나. 픽셀 데이터의 구체 타입은 구현 모듈이 정한다.
public protocol VideoFrame: Sendable {
    var timestamp: VideoTimestamp { get }
}

/// 메타데이터를 추출하고 프레임을 시간순으로 공급한다. 임의 탐색과 재생은 하지 않는다.
public protocol VideoFrameProvider: Sendable {
    associatedtype Frame: VideoFrame
    func metadata() async throws -> VideoMetadata
    /// 프레임을 시간순으로 하나씩 준다. 소비자가 느리면 읽기를 멈춘다. `span`이 nil이면 전체다.
    func frames(in span: TimeSpan?) -> AsyncThrowingStream<Frame, Error>
}

/// 프레임 하나에서 인물 박스를 찾아 Source 좌표로 준다. 프레임 사이를 잇지 않는다.
public protocol PersonDetector: Sendable {
    associatedtype Frame: VideoFrame
    var version: String { get }
    func detect(in frame: Frame) async throws -> [PersonDetection]
}

public enum TrackingStep: Sendable, Equatable {
    case tracked(TrackingObservation)
    case failed(TrackingFailure.Reason)
}

/// 대상 한 명의 위치를 프레임마다 갱신한다. 다른 인물로 전환하지 않는다.
public protocol PersonTracker: Sendable {
    associatedtype Frame: VideoFrame
    var version: String { get }
    /// 대상을 정하고 추적을 시작한다. `frame`은 `target.initialBox`가 있는 프레임이다.
    func start(target: TrackingTarget, in frame: Frame) async throws
    /// 다음 프레임에서 대상의 위치를 준다. 찾지 못하면 사유를 준다.
    func track(in frame: Frame) async throws -> TrackingStep
    func finish() async
}

/// 박스 영역의 외형을 요약하고 두 요약의 유사도를 준다. Phase 3에서 구현한다.
public protocol PersonReIdentifier: Sendable {
    associatedtype Frame: VideoFrame
    associatedtype Descriptor: Sendable
    func describe(_ box: PixelRect, in frame: Frame) async throws -> Descriptor
    /// 0에서 1 사이. 클수록 같은 사람일 가능성이 높다.
    func similarity(_ a: Descriptor, _ b: Descriptor) -> Double
}

/// 시간별 점의 흔들림을 줄인다. 경계 처리는 하지 않는다.
public protocol TrajectorySmoother: Sendable {
    func smooth(_ points: [TimedPoint], configuration: ReframingConfiguration) -> [TimedPoint]
}

/// 추적 경로와 설정으로 크롭 경로를 만든다. 실패 정책과 경계 처리를 포함한다.
public protocol CropPathGenerator: Sendable {
    func makeCropPath(
        from trajectory: TrackingTrajectory, sourceSize: PixelSize, configuration: ReframingConfiguration
    ) -> CropPath
}

public struct ExportConfiguration: Codable, Sendable, Equatable {
    public enum Container: String, Codable, Sendable { case mp4, mov }
    public enum Codec: String, Codable, Sendable { case h264, hevc }

    public var container: Container
    public var codec: Codec
    /// 가로세로가 짝수여야 한다.
    public var outputSize: PixelSize
    /// 초당 비트 수. nil이면 인코더 기본값이다.
    public var bitRate: Int?
    /// 출력 경로에 파일이 있을 때 덮어쓸지. 원본과 같은 경로는 이 값과 무관하게 거부한다.
    public var overwrite: Bool
    /// 출력 프레임레이트의 상한. 원본이 이보다 빠르면 프레임을 건너뛴다. nil이면 원본의 모든 프레임을 쓴다.
    /// 남기는 프레임의 시각은 원본 그대로다.
    public var maximumFrameRate: Double?
    /// 내보낼 원본의 시간 범위들. 시간순이고 겹치지 않아야 한다. 범위 사이는 잘라 내고 이어 붙인다. nil이면 전체를 내보낸다.
    public var ranges: [TimeSpan]?

    public init(
        container: Container = .mp4, codec: Codec = .h264, outputSize: PixelSize, bitRate: Int? = nil, overwrite: Bool = false,
        maximumFrameRate: Double? = nil, ranges: [TimeSpan]? = nil
    ) {
        self.maximumFrameRate = maximumFrameRate
        self.ranges = ranges
        self.container = container
        self.codec = codec
        self.outputSize = outputSize
        self.bitRate = bitRate
        self.overwrite = overwrite
    }
}

extension ExportConfiguration {
    /// 화질 단계에 맞는 비트레이트. 픽셀 수와 프레임레이트에 비례하고, HEVC는 같은 화질에 더 적게 쓴다.
    public enum Quality: String, Codable, Sendable, CaseIterable {
        case low, medium, high

        /// 픽셀 하나가 프레임마다 쓰는 비트 수(H.264 기준).
        var bitsPerPixel: Double {
            switch self {
            case .low: 0.06
            case .medium: 0.10
            case .high: 0.16
            }
        }
    }

    public static func bitRate(quality: Quality, codec: Codec, outputSize: PixelSize, frameRate: Double) -> Int {
        let efficiency = codec == .hevc ? 0.6 : 1.0
        let rate = max(1, frameRate)
        return Int((outputSize.width * outputSize.height * rate * quality.bitsPerPixel * efficiency).rounded())
    }
}

/// 잘라 이어 붙인 출력의 시각을 원본의 시각으로 되돌린다.
public struct RangeTimeMap: Sendable, Equatable {
    public let ranges: [TimeSpan]

    public init(ranges: [TimeSpan]) {
        self.ranges = ranges
    }

    public var totalDuration: Double { ranges.reduce(0) { $0 + $1.duration } }

    /// 출력에서 `seconds`초인 곳의 원본 시각(초). 끝을 넘으면 마지막 범위의 끝이다.
    public func sourceSeconds(forOutput seconds: Double) -> Double {
        var remaining = max(0, seconds)
        for range in ranges {
            if remaining < range.duration { return range.start.seconds + remaining }
            remaining -= range.duration
        }
        return ranges.last?.end.seconds ?? seconds
    }
}

/// 프레임레이트 상한에 맞춰 프레임을 고른다. 일정한 격자 시각을 지날 때마다 프레임 하나를 남긴다.
public struct FrameRateLimiter: Sendable {
    private let interval: Double
    private var nextDue: Double?

    public init(maximumFrameRate: Double) {
        interval = 1 / max(1, maximumFrameRate)
    }

    /// 이 시각의 프레임을 남길지.
    public mutating func keeps(_ seconds: Double) -> Bool {
        guard let due = nextDue else {
            nextDue = seconds + interval
            return true
        }
        // 원본의 프레임 간격이 상한과 거의 같을 때 반올림 오차로 프레임을 버리지 않게 조금 여유를 둔다.
        guard seconds >= due - 0.002 else { return false }
        // 격자를 유지하되, 프레임이 한참 없었으면 격자를 지금으로 옮긴다.
        nextDue = seconds > due + interval ? seconds + interval : due + interval
        return true
    }
}

public enum ExportProgress: Sendable, Equatable {
    /// 0에서 1 사이.
    case progress(Double)
    case finished(URL)
}

/// 크롭 경로를 적용해 새 파일로 쓴다. 원본을 수정하지 않는다.
public protocol VideoExporter: Sendable {
    /// 취소는 스트림을 소비하는 Task를 취소해서 한다. 취소하거나 실패하면 임시 파일을 지운다.
    func export(
        source: URL, cropPath: CropPath, to destination: URL, configuration: ExportConfiguration
    ) -> AsyncThrowingStream<ExportProgress, Error>
}

/// 분석 결과를 저장하고 읽는다. Phase 2에서 구현한다.
public protocol AnalysisCache: Sendable {
    /// 지문이나 엔진 버전이 다르면 nil을 준다.
    func load(for asset: VideoAsset, engine: EngineVersion) async throws -> AnalysisResult?
    func save(_ result: AnalysisResult) async throws
}
