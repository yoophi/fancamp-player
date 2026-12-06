import Foundation
import Testing
@testable import FanCamCore

@Suite struct VideoTimestampTests {
    @Test func equalValuesWithDifferentTimescalesAreEqual() {
        let a = VideoTimestamp(value: 1, timescale: 2)
        let b = VideoTimestamp(value: 300, timescale: 600)
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(Set([a, b]).count == 1)
    }

    @Test func comparesExactlyAcrossTimescales() {
        // 1001/30000과 1/30은 Double로는 거의 같지만 정확히 비교해야 한다.
        let ntsc = VideoTimestamp(value: 1001, timescale: 30000)
        let exact = VideoTimestamp(value: 1, timescale: 30)
        #expect(exact < ntsc)
        #expect(ntsc > exact)
        #expect(ntsc != exact)
    }

    @Test func comparesLargeValuesWithoutOverflow() {
        let a = VideoTimestamp(value: .max - 1, timescale: .max)
        let b = VideoTimestamp(value: .max, timescale: .max)
        #expect(a < b)
    }

    @Test func secondsSince() {
        let a = VideoTimestamp(value: 3003, timescale: 30000)
        let b = VideoTimestamp(value: 1001, timescale: 30000)
        #expect(abs(a.seconds(since: b) - 2002.0 / 30000.0) < 1e-12)
    }

    @Test func spanContainsStartButNotEnd() {
        let span = TimeSpan(start: VideoTimestamp(seconds: 1), end: VideoTimestamp(seconds: 2))
        #expect(span.contains(VideoTimestamp(seconds: 1)))
        #expect(span.contains(VideoTimestamp(seconds: 1.5)))
        #expect(!span.contains(VideoTimestamp(seconds: 2)))
        #expect(span.duration == 1)
    }

    @Test func survivesJSONRoundTrip() throws {
        let original = VideoTimestamp(value: 123_456_789, timescale: 90000)
        let decoded = try JSONDecoder().decode(VideoTimestamp.self, from: JSONEncoder().encode(original))
        #expect(decoded.value == original.value)
        #expect(decoded.timescale == original.timescale)
    }
}
