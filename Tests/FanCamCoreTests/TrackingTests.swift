import Foundation
import Testing
@testable import FanCamCore

private func time(_ seconds: Double) -> VideoTimestamp { VideoTimestamp(seconds: seconds, timescale: 30000) }
private let box = PixelRect(x: 100, y: 100, width: 200, height: 600)
private func tracked(_ seconds: Double) -> TrackingStep {
    .tracked(TrackingObservation(timestamp: time(seconds), boundingBox: box, confidence: 1))
}
private func detection(_ rect: PixelRect) -> PersonDetection {
    PersonDetection(timestamp: .zero, boundingBox: rect, confidence: 1)
}

@Suite struct TrajectoryBuilderTests {
    let target = TrackingTarget(trackID: 0, selectedAt: time(0), initialBox: box)

    @Test func mergesConsecutiveFailuresIntoOneSpan() {
        var builder = TrajectoryBuilder(target: target)
        builder.append(tracked(0), at: time(0))
        builder.append(.failed(.lost), at: time(1))
        builder.append(.failed(.drifted), at: time(2))
        builder.append(tracked(3), at: time(3))
        builder.append(tracked(4), at: time(4))
        let trajectory = builder.finish()
        #expect(trajectory.observations.count == 3)
        // 구간은 처음 실패한 시각부터 다시 성공한 시각까지이고, 사유는 처음 것을 유지한다.
        #expect(trajectory.failures == [TrackingFailure(span: TimeSpan(start: time(1), end: time(3)), reason: .lost)])
        #expect(trajectory.failureDuration == 2)
    }

    @Test func closesOpenFailureAtEndOfVideo() {
        var builder = TrajectoryBuilder(target: target)
        builder.append(tracked(0), at: time(0))
        builder.append(.failed(.lost), at: time(1))
        builder.append(.failed(.lost), at: time(2))
        let trajectory = builder.finish(end: time(5))
        #expect(trajectory.failures == [TrackingFailure(span: TimeSpan(start: time(1), end: time(5)), reason: .lost)])
    }

    @Test func separateFailuresStaySeparate() {
        var builder = TrajectoryBuilder(target: target)
        for (t, ok) in [(0.0, true), (1, false), (2, true), (3, false), (4, true)] {
            builder.append(ok ? tracked(t) : .failed(.lost), at: time(t))
        }
        #expect(builder.finish().failures.count == 2)
    }

    @Test func noFailuresWhenAlwaysTracked() {
        var builder = TrajectoryBuilder(target: target)
        builder.append(tracked(0), at: time(0))
        builder.append(tracked(1), at: time(1))
        #expect(builder.finish(end: time(2)).failures.isEmpty)
    }
}

@Suite struct DriftMonitorTests {
    let far = PixelRect(x: 1000, y: 100, width: 200, height: 600)

    @Test func overlappingDetectionConfirms() {
        var monitor = DriftMonitor(minimumIoU: 0.3, patience: 3)
        #expect(monitor.check(box, against: [detection(far), detection(box)]) == .confirmed(iou: 1))
        #expect(!monitor.isDrifted)
    }

    @Test func driftsOnlyAfterPatienceRunsOut() {
        var monitor = DriftMonitor(minimumIoU: 0.3, patience: 3)
        monitor.check(box, against: [detection(far)])
        monitor.check(box, against: [detection(far)])
        #expect(!monitor.isDrifted)
        monitor.check(box, against: [detection(far)])
        #expect(monitor.isDrifted)
    }

    @Test func emptyDetectionsAreNotEvidence() {
        // 검출기가 아무도 못 찾았다고 해서 추적이 틀렸다고 볼 수 없다.
        var monitor = DriftMonitor(minimumIoU: 0.3, patience: 2)
        monitor.check(box, against: [detection(far)])
        for _ in 0..<10 { #expect(monitor.check(box, against: []) == DriftMonitor.Evidence.none) }
        #expect(!monitor.isDrifted)
        #expect(monitor.consecutiveUnconfirmed == 1)
    }

    @Test func confirmationResetsTheCount() {
        var monitor = DriftMonitor(minimumIoU: 0.3, patience: 2)
        monitor.check(box, against: [detection(far)])
        monitor.check(box, against: [detection(box)])
        monitor.check(box, against: [detection(far)])
        #expect(!monitor.isDrifted)
    }
}

@Suite struct TrajectorySplicingTests {
    private func time(_ seconds: Double) -> VideoTimestamp { VideoTimestamp(seconds: seconds) }
    private func observation(_ seconds: Double, x: Double) -> TrackingObservation {
        TrackingObservation(timestamp: time(seconds), boundingBox: PixelRect(x: x, y: 0, width: 10, height: 10), confidence: 1)
    }
    private let target = TrackingTarget(trackID: 0, selectedAt: VideoTimestamp(seconds: 0), initialBox: PixelRect(x: 0, y: 0, width: 10, height: 10))

    @Test func replacesOnlyInsideSpan() {
        let original = TrackingTrajectory(
            target: target, observations: [observation(0, x: 0), observation(1, x: 0)],
            failures: [TrackingFailure(span: TimeSpan(start: time(2), end: time(10)), reason: .lost)])
        let segment = TrackingTrajectory(
            target: target, observations: [observation(4, x: 50), observation(5, x: 50), observation(8, x: 99)],
            failures: [TrackingFailure(span: TimeSpan(start: time(6), end: time(9)), reason: .lost)])

        let merged = original.replacing(TimeSpan(start: time(4), end: time(7)), with: segment)

        #expect(merged.observations.map(\.timestamp.seconds) == [0, 1, 4, 5])
        // 앞쪽 실패는 4초에서 잘리고, 새 구간의 실패는 7초에서 잘리고, 7초 이후의 기존 실패는 남는다.
        #expect(merged.failures.map { [$0.span.start.seconds, $0.span.end.seconds] } == [[2, 4], [6, 7], [7, 10]])
    }

    @Test func seedSpanEndsAtNextSeed() {
        let box = PixelRect(x: 0, y: 0, width: 10, height: 10)
        let seeds = [TrackingSeed(timestamp: time(60), box: box), TrackingSeed(timestamp: time(90), box: box)]
        #expect(seeds.span(of: seeds[0], end: time(200)) == TimeSpan(start: time(60), end: time(90)))
        #expect(seeds.span(of: seeds[1], end: time(200)) == TimeSpan(start: time(90), end: time(200)))
    }
}

@Suite struct ManualBoxFillingTests {
    private func time(_ seconds: Double) -> VideoTimestamp { VideoTimestamp(seconds: seconds) }
    private func observation(_ seconds: Double, x: Double) -> TrackingObservation {
        TrackingObservation(timestamp: time(seconds), boundingBox: PixelRect(x: x, y: 0, width: 10, height: 10), confidence: 1)
    }
    private func manual(_ seconds: Double, x: Double) -> TrackingSeed {
        TrackingSeed(timestamp: time(seconds), box: PixelRect(x: x, y: 0, width: 10, height: 10))
    }
    private let target = TrackingTarget(trackID: 0, selectedAt: VideoTimestamp(seconds: 0), initialBox: PixelRect(x: 0, y: 0, width: 10, height: 10))
    /// 1초까지 추적, 1~5초는 가려져 실패, 5초부터 다시 추적.
    private var occluded: TrackingTrajectory {
        TrackingTrajectory(
            target: target, observations: [observation(0.5, x: 0), observation(1, x: 0), observation(5, x: 400), observation(5.5, x: 400)],
            failures: [TrackingFailure(span: TimeSpan(start: time(1), end: time(5)), reason: .lost)])
    }

    @Test func oneManualBoxBridgesToBothNeighbours() {
        let filled = occluded.filling(with: [manual(3, x: 100)], interval: 0.5)
        // 1초(x=0) → 3초(x=100) → 5초(x=400)를 직선으로 잇는다.
        func x(at seconds: Double) -> Double? { filled.observations.first { abs($0.timestamp.seconds - seconds) < 0.001 }?.boundingBox.x }
        #expect(x(at: 3) == 100)
        #expect(abs((x(at: 2) ?? -1) - 50) < 0.001)
        #expect(abs((x(at: 4) ?? -1) - 250) < 0.001)
        #expect(filled.failures.isEmpty)
        // 관측 사이가 간격보다 크게 비지 않는다.
        let times = filled.observations.map(\.timestamp.seconds)
        #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 <= 0.5 + 0.001 })
    }

    @Test func twoManualBoxesInterpolateBetweenThemOnce() {
        let filled = occluded.filling(with: [manual(2, x: 100), manual(4, x: 300)], interval: 0.5)
        let between = filled.observations.filter { abs($0.timestamp.seconds - 3) < 0.001 }
        #expect(between.count == 1)
        #expect(abs((between.first?.boundingBox.x ?? -1) - 200) < 0.001)
        #expect(filled.failures.isEmpty)
    }

    @Test func farNeighbourIsNotBridged() {
        let filled = occluded.filling(with: [manual(3, x: 100)], interval: 0.5, maximumBridge: 1)
        // 양쪽 이웃이 모두 2초 떨어져 있어 잇지 않는다. 박스 하나만 더해지고 실패 구간은 그대로다.
        #expect(filled.observations.count == occluded.observations.count + 1)
        #expect(filled.failures == occluded.failures)
    }

    @Test func manualBoxesFarApartStillTween() {
        // 1~5초가 비어 있고 이웃까지 잇는 한도는 0.1초뿐이다. 그래도 수동 박스끼리는 잇는다.
        let filled = occluded.filling(with: [manual(2, x: 100), manual(4, x: 300)], interval: 0.5, maximumBridge: 0.1, blend: 0)
        let middle = filled.observations.first { abs($0.timestamp.seconds - 3) < 0.001 }
        #expect(abs((middle?.boundingBox.x ?? -1) - 200) < 0.001)
        // 수동 박스 사이의 실패 구간만 지워진다.
        #expect(filled.failures.map { [$0.span.start.seconds, $0.span.end.seconds] } == [[1, 2], [4, 5]])
    }

    @Test func tweenChangesSizeAsWellAsPosition() {
        let small = TrackingSeed(timestamp: time(2), box: PixelRect(x: 0, y: 0, width: 100, height: 200))
        let large = TrackingSeed(timestamp: time(4), box: PixelRect(x: 100, y: 50, width: 300, height: 600))
        let filled = occluded.filling(with: [small, large], interval: 0.5)
        let middle = filled.observations.first { abs($0.timestamp.seconds - 3) < 0.001 }?.boundingBox
        #expect(middle == PixelRect(x: 50, y: 25, width: 200, height: 400))
    }

    @Test func manualBoxOverridesNearbyTracking() {
        // 5초에 추적 결과(x=400)가 있지만 사용자가 5초에 직접 박스(x=999)를 그렸다.
        let filled = occluded.filling(with: [manual(5, x: 999)], interval: 0.5)
        let atFive = filled.observations.filter { abs($0.timestamp.seconds - 5) < 0.001 }
        #expect(atFive.count == 1)
        #expect(atFive.first?.boundingBox.x == 999)
    }

    @Test func coverageOfBridgedManualBoxSpansToItsNeighbours() {
        // 가려진 곳의 수동 박스는 앞뒤 추적 결과까지 이어지므로 1~5초가 수동 구간이다.
        let coverage = occluded.manualCoverage(with: [manual(3, x: 100)], interval: 0.5)
        #expect(coverage == [TimeSpan(start: time(1), end: time(5))])
    }

    @Test func coverageInsideTrackedSpanOverlapsTheDroppedTracking() {
        // 0~4초를 0.5초 간격으로 추적한 곳의 2초에 수동 박스. 앞뒤 0.5초의 추적 결과를 대신한다.
        let tracked = TrackingTrajectory(target: target, observations: stride(from: 0.0, through: 4.0, by: 0.5).map { observation($0, x: 0) })
        let coverage = tracked.manualCoverage(with: [manual(2, x: 100)], interval: 0.5)
        #expect(coverage == [TimeSpan(start: time(1), end: time(3))])
    }

    @Test func coverageMergesNeighbouringManualBoxesAndKeepsIsolatedOnes() {
        // 추적 결과가 없는 곳의 수동 박스 둘은 한 구간으로 이어진다. 추적 결과에서 10초보다 먼 하나는 점으로 남는다.
        let far = TrackingTrajectory(target: target, observations: [observation(0, x: 0)])
        let coverage = far.manualCoverage(with: [manual(20, x: 0), manual(22, x: 50), manual(40, x: 0)], interval: 0.5)
        #expect(coverage == [TimeSpan(start: time(20), end: time(40))])
        let alone = far.manualCoverage(with: [manual(30, x: 0)], interval: 0.5)
        #expect(alone == [TimeSpan(start: time(30), end: time(30))])
        #expect(far.manualCoverage(with: [], interval: 0.5).isEmpty)
    }

    @Test func removingSpanDropsObservationsAndFailuresInside() {
        let removed = occluded.removing(TimeSpan(start: time(0), end: time(1.001)))
        #expect(removed.observations.map(\.timestamp.seconds) == [5, 5.5])
        // 구간 밖의 실패 구간은 남는다.
        #expect(removed.failures == [TrackingFailure(span: TimeSpan(start: time(1.001), end: time(5)), reason: .lost)])
        let all = occluded.removing(TimeSpan(start: time(0), end: time(10)))
        #expect(all.observations.isEmpty && all.failures.isEmpty)
    }

    @Test func deletedSegmentBetweenManualBoxesIsNotBridgedAndBecomesLost() {
        // 추적 결과가 없는 곳에 수동 박스 셋. 가운데와 마지막 사이를 사용자가 지웠다.
        let empty = TrackingTrajectory(target: target)
        let boxes = [manual(10, x: 0), manual(12, x: 100), manual(14, x: 200)]
        let gap = TimeSpan(start: time(12), end: time(14))
        let filled = empty.filling(with: boxes, interval: 0.5, gaps: [gap])
        let times = filled.observations.map(\.timestamp.seconds)
        // 10~12초는 이어지고, 12~14초 사이에는 관측이 없다. 양 끝의 수동 박스는 남는다.
        #expect(times.contains(11) && times.contains(12) && times.contains(14))
        #expect(!times.contains { $0 > 12.001 && $0 < 13.999 })
        #expect(filled.failures == [TrackingFailure(span: gap, reason: .lost)])
        // 수동 구간은 10~12초와 14초의 점으로 갈린다.
        #expect(empty.manualCoverage(with: boxes, interval: 0.5, gaps: [gap]) == [TimeSpan(start: time(10), end: time(12)), TimeSpan(start: time(14), end: time(14))])
        // 지운 구간이 없으면 전부 이어진다.
        #expect(empty.filling(with: boxes, interval: 0.5).failures.isEmpty)
    }

    @Test func deletedSegmentNextToTrackingKeepsExistingFailureAsOneLostSpan() {
        // 1~5초가 끊긴 곳의 3초에 수동 박스. 3초와 뒤쪽 추적(5초) 사이를 지웠다.
        let gap = TimeSpan(start: time(3), end: time(5))
        let filled = occluded.filling(with: [manual(3, x: 100)], interval: 0.5, gaps: [gap])
        let times = filled.observations.map(\.timestamp.seconds)
        #expect(times.contains(2) && times.contains(3))
        #expect(!times.contains { $0 > 3.001 && $0 < 4.999 })
        #expect(filled.failures == [TrackingFailure(span: gap, reason: .lost)])
    }
}

@Suite struct BlankSpanTests {
    @Test func documentKeepsBlanksAcrossSaveAndLoad() throws {
        let fingerprint = AssetFingerprint(fileSize: 1, modificationDate: Date(timeIntervalSince1970: 0), contentHash: "h")
        let engine = EngineVersion(detector: "d", tracker: "t", schema: 2)
        let saved = AnalysisDocument(fingerprint: fingerprint, engine: engine, sourceSize: PixelSize(width: 10, height: 10), blanks: [span(1, 2)])
        let loaded = try JSONDecoder().decode(AnalysisDocument.self, from: JSONEncoder().encode(saved))
        #expect(loaded.blanks == [span(1, 2)])
        // 공백이 없으면 항목을 쓰지 않는다. 공백이 생기기 전의 문서도 그대로 열린다.
        let empty = AnalysisDocument(fingerprint: fingerprint, engine: engine, sourceSize: PixelSize(width: 10, height: 10), blanks: [])
        let json = String(decoding: try JSONEncoder().encode(empty), as: UTF8.self)
        #expect(!json.contains("blanks"))
        #expect(try JSONDecoder().decode(AnalysisDocument.self, from: Data(json.utf8)).blanks == nil)
    }

    private func time(_ seconds: Double) -> VideoTimestamp { VideoTimestamp(seconds: seconds) }
    private func span(_ a: Double, _ b: Double) -> TimeSpan { TimeSpan(start: time(a), end: time(b)) }
    private let target = TrackingTarget(trackID: 0, selectedAt: VideoTimestamp(seconds: 0), initialBox: PixelRect(x: 0, y: 0, width: 10, height: 10))
    /// 0~4초를 0.5초 간격으로 추적했고 4~6초는 끊겼다.
    private var tracked: TrackingTrajectory {
        TrackingTrajectory(
            target: target,
            observations: stride(from: 0.0, through: 4.0, by: 0.5).map {
                TrackingObservation(timestamp: time($0), boundingBox: PixelRect(x: $0 * 10, y: 0, width: 10, height: 10), confidence: 1)
            },
            failures: [TrackingFailure(span: span(4, 6), reason: .lost)])
    }

    @Test func blankDropsObservationsInsideIncludingBothEnds() {
        let result = tracked.excluding([span(1, 2)])
        #expect(result.observations.map(\.timestamp.seconds) == [0, 0.5, 2.5, 3, 3.5, 4])
        // 공백은 끊긴 구간으로 치지 않는다.
        #expect(result.failures == tracked.failures)
        // 원래 경로는 그대로다.
        #expect(tracked.observations.count == 9)
        #expect(tracked.excluding([]) == tracked)
    }

    @Test func blankClipsFailuresItCovers() {
        #expect(tracked.excluding([span(3, 5)]).failures == [TrackingFailure(span: span(5, 6), reason: .lost)])
        #expect(tracked.excluding([span(3.5, 7)]).failures.isEmpty)
        #expect(tracked.excluding([span(4.5, 5)]).failures == [
            TrackingFailure(span: span(4, 4.5), reason: .lost), TrackingFailure(span: span(5, 6), reason: .lost),
        ])
    }

    @Test func spansMergeAndSubtract() {
        #expect([span(5, 7), span(1, 3), span(2, 4), span(9, 9)].merged() == [span(1, 4), span(5, 7)])
        #expect([span(0, 10)].subtracting([span(2, 3), span(6, 8)]) == [span(0, 2), span(3, 6), span(8, 10)])
        #expect([span(0, 4), span(6, 9)].subtracting([span(3, 7)]) == [span(0, 3), span(7, 9)])
        #expect([span(2, 3)].subtracting([span(0, 5)]).isEmpty)
    }
}
