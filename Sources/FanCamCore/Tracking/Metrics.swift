import Foundation

/// 반복해서 잰 시간의 요약.
public struct DurationSamples: Sendable, Codable {
    public private(set) var milliseconds: [Double] = []

    public init() {}

    public mutating func add(_ duration: Duration) {
        milliseconds.append(Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15)
    }

    public var count: Int { milliseconds.count }
    public var total: Double { milliseconds.reduce(0, +) }
    public var mean: Double { milliseconds.isEmpty ? 0 : total / Double(milliseconds.count) }

    /// `p`는 0에서 1 사이다.
    public func percentile(_ p: Double) -> Double {
        guard !milliseconds.isEmpty else { return 0 }
        let sorted = milliseconds.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }

    public var summary: String {
        String(format: "평균 %.1f ms, 95번째 백분위 %.1f ms (%d회)", mean, percentile(0.95), count)
    }
}

/// 분석 한 번의 측정값.
public struct AnalysisMetrics: Sendable, Codable {
    public var frameCount = 0
    public var totalSeconds = 0.0
    public var tracking = DurationSamples()
    public var detection = DurationSamples()
    /// 검출 대조 결과별 횟수.
    public var confirmedChecks = 0
    public var unconfirmedChecks = 0
    public var emptyChecks = 0

    public init() {}

    public var framesPerSecond: Double { totalSeconds > 0 ? Double(frameCount) / totalSeconds : 0 }
}
