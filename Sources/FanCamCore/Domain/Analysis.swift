import Foundation

public struct EngineVersion: Codable, Sendable, Hashable {
    public var detector: String
    public var tracker: String
    public var schema: Int

    public init(detector: String, tracker: String, schema: Int) {
        self.detector = detector
        self.tracker = tracker
        self.schema = schema
    }
}

public struct AnalysisSettings: Codable, Sendable, Hashable {
    /// 몇 프레임마다 추적 박스를 검출 결과와 대조할지. 1이면 매 프레임, 0이면 대조하지 않는다.
    public var detectionInterval: Int
    /// 몇 프레임마다 추적 결과를 기록할지.
    public var trackingInterval: Int
    /// 분석용 프레임의 긴 변 최대 길이. nil이면 줄이지 않는다.
    public var analysisMaxDimension: Int?
    /// 추적기의 신뢰도가 이 값보다 낮으면 `lost`다.
    public var minimumTrackingConfidence: Double
    /// 추적 박스와 가장 많이 겹치는 검출의 IoU가 이 값보다 낮으면 `drifted`다.
    public var minimumDetectionIoU: Double

    public init(
        detectionInterval: Int = 5, trackingInterval: Int = 1, analysisMaxDimension: Int? = nil,
        minimumTrackingConfidence: Double = 0.3, minimumDetectionIoU: Double = 0.3
    ) {
        self.detectionInterval = detectionInterval
        self.trackingInterval = trackingInterval
        self.analysisMaxDimension = analysisMaxDimension
        self.minimumTrackingConfidence = minimumTrackingConfidence
        self.minimumDetectionIoU = minimumDetectionIoU
    }
}

/// 영상 하나의 분석 결과. 크롭 경로는 담지 않는다(설정이 바뀔 때마다 다시 계산한다).
public struct AnalysisResult: Codable, Sendable {
    public var fingerprint: AssetFingerprint?
    public var sourceSize: PixelSize
    public var engine: EngineVersion
    public var settings: AnalysisSettings
    public var detections: [PersonDetection]
    public var trajectories: [TrackingTrajectory]

    public init(
        fingerprint: AssetFingerprint? = nil, sourceSize: PixelSize, engine: EngineVersion,
        settings: AnalysisSettings, detections: [PersonDetection] = [], trajectories: [TrackingTrajectory] = []
    ) {
        self.fingerprint = fingerprint
        self.sourceSize = sourceSize
        self.engine = engine
        self.settings = settings
        self.detections = detections
        self.trajectories = trajectories
    }
}
