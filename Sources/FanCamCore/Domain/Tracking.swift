import Foundation

/// 프레임 하나에서 찾은 인물. 프레임 사이의 동일인 여부는 담지 않는다.
public struct PersonDetection: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var timestamp: VideoTimestamp
    /// Source 좌표.
    public var boundingBox: PixelRect
    public var confidence: Double

    public init(id: UUID = UUID(), timestamp: VideoTimestamp, boundingBox: PixelRect, confidence: Double) {
        self.id = id
        self.timestamp = timestamp
        self.boundingBox = boundingBox
        self.confidence = confidence
    }
}

/// 추적 대상이 한 시각에 있던 위치.
public struct TrackingObservation: Codable, Sendable, Equatable {
    public var timestamp: VideoTimestamp
    /// Source 좌표.
    public var boundingBox: PixelRect
    public var confidence: Double

    public init(timestamp: VideoTimestamp, boundingBox: PixelRect, confidence: Double) {
        self.timestamp = timestamp
        self.boundingBox = boundingBox
        self.confidence = confidence
    }
}

public struct TrackingTarget: Codable, Sendable, Equatable {
    public var trackID: Int
    public var selectedAt: VideoTimestamp
    public var initialBox: PixelRect

    public init(trackID: Int, selectedAt: VideoTimestamp, initialBox: PixelRect) {
        self.trackID = trackID
        self.selectedAt = selectedAt
        self.initialBox = initialBox
    }
}

/// 대상을 찾지 못한 구간.
public struct TrackingFailure: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable {
        /// 추적기가 결과를 주지 않거나 신뢰도가 낮다.
        case lost
        /// 추적 박스와 겹치는 검출이 없다.
        case drifted
        /// 대상 후보가 둘 이상이고 구분할 수 없다.
        case ambiguous
        /// 화면 경계에 닿은 뒤 사라졌다.
        case outOfFrame
    }

    public var span: TimeSpan
    public var reason: Reason

    public init(span: TimeSpan, reason: Reason) {
        self.span = span
        self.reason = reason
    }
}

/// 대상 한 명의 추적 결과.
public struct TrackingTrajectory: Codable, Sendable, Equatable {
    public var target: TrackingTarget
    /// 시간순.
    public var observations: [TrackingObservation]
    /// 시간순. 서로 겹치지 않는다.
    public var failures: [TrackingFailure]

    public init(target: TrackingTarget, observations: [TrackingObservation] = [], failures: [TrackingFailure] = []) {
        self.target = target
        self.observations = observations
        self.failures = failures
    }

    /// 실패 구간 길이의 합(초).
    public var failureDuration: Double {
        failures.reduce(0) { $0 + $1.span.duration }
    }
}
