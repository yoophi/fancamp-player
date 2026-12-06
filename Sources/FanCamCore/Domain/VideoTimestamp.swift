import Foundation

/// 유리수로 표현한 시각. `CMTime`의 값과 timescale을 그대로 옮긴다.
///
/// 원본의 Presentation Timestamp를 손실 없이 보존한다.
/// 비교와 동등성은 값이 같은지로 판단한다(1/2와 2/4는 같다).
public struct VideoTimestamp: Codable, Sendable, Comparable, Hashable {
    public var value: Int64
    public var timescale: Int32

    public init(value: Int64, timescale: Int32) {
        precondition(timescale > 0, "timescale은 양수여야 한다")
        self.value = value
        self.timescale = timescale
    }

    /// 초 단위 값으로 만든다. 테스트와 CLI 인자에 쓴다.
    public init(seconds: Double, timescale: Int32 = 600) {
        self.init(value: Int64((seconds * Double(timescale)).rounded()), timescale: timescale)
    }

    public static let zero = VideoTimestamp(value: 0, timescale: 1)

    public var seconds: Double { Double(value) / Double(timescale) }

    /// `earlier`부터 이 시각까지의 초.
    public func seconds(since earlier: VideoTimestamp) -> Double {
        seconds - earlier.seconds
    }

    public static func == (lhs: VideoTimestamp, rhs: VideoTimestamp) -> Bool {
        Int128(lhs.value) * Int128(rhs.timescale) == Int128(rhs.value) * Int128(lhs.timescale)
    }

    public static func < (lhs: VideoTimestamp, rhs: VideoTimestamp) -> Bool {
        Int128(lhs.value) * Int128(rhs.timescale) < Int128(rhs.value) * Int128(lhs.timescale)
    }

    public func hash(into hasher: inout Hasher) {
        let divisor = Self.gcd(abs(value), Int64(timescale))
        hasher.combine(value / divisor)
        hasher.combine(Int64(timescale) / divisor)
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var (a, b) = (a, b)
        while b != 0 { (a, b) = (b, a % b) }
        return max(a, 1)
    }
}

/// 시작과 끝이 있는 구간. 끝은 포함하지 않는다.
public struct TimeSpan: Codable, Sendable, Hashable {
    public var start: VideoTimestamp
    public var end: VideoTimestamp

    public init(start: VideoTimestamp, end: VideoTimestamp) {
        self.start = start
        self.end = end
    }

    public var duration: Double { end.seconds(since: start) }

    public func contains(_ time: VideoTimestamp) -> Bool {
        time >= start && time < end
    }
}
