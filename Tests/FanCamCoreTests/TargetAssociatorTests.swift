import Testing
@testable import FanCamCore

private func time(_ frame: Int) -> VideoTimestamp { VideoTimestamp(value: Int64(frame) * 1001, timescale: 30000) }
private func box(x: Double) -> PixelRect { PixelRect(x: x, y: 300, width: 200, height: 600) }
private typealias Candidate = TargetAssociator.Candidate

@Suite struct TargetAssociatorTests {
    @Test func followsMovingTarget() {
        var associator = TargetAssociator(initialBox: box(x: 100), at: time(0))
        for frame in 1...60 {
            let decision = associator.step(candidates: [Candidate(box: box(x: 100 + Double(frame) * 10), similarity: 0.9)], at: time(frame))
            guard case .matched(_, let matched, _, let updates) = decision else {
                Issue.record("프레임 \(frame)에서 놓쳤다: \(decision)")
                return
            }
            #expect(matched.x == 100 + Double(frame) * 10)
            #expect(updates)
        }
        // 초당 약 300픽셀로 움직였다.
        #expect(abs(associator.velocity.x - 10 * 30000.0 / 1001) < 5)
    }

    @Test func doesNotSwitchToLookAlikePositionWithDifferentAppearance() {
        // 대상이 가려져 검출에서 빠지고, 같은 자리에 외형이 다른 사람만 검출된다.
        var associator = TargetAssociator(initialBox: box(x: 500), at: time(0))
        _ = associator.step(candidates: [Candidate(box: box(x: 500), similarity: 0.9)], at: time(1))
        for frame in 2...40 {
            let decision = associator.step(candidates: [Candidate(box: box(x: 510), similarity: 0.3)], at: time(frame))
            if case .matched = decision { Issue.record("프레임 \(frame)에서 다른 사람을 대상으로 골랐다") }
        }
        #expect(associator.isLost)
    }

    @Test func prefersMatchingAppearanceWhenTwoPeopleCross() throws {
        // 두 사람이 같은 자리에서 겹친다. 위치만 보면 구분할 수 없지만 외형이 다르다.
        var associator = TargetAssociator(initialBox: box(x: 500), at: time(0))
        let decision = associator.step(
            candidates: [Candidate(box: box(x: 520), similarity: 0.35), Candidate(box: box(x: 490), similarity: 0.92)], at: time(1))
        guard case .matched(let index, _, _, let updates) = decision else {
            Issue.record("대상을 고르지 못했다: \(decision)")
            return
        }
        #expect(index == 1)
        // 겹쳐 있을 때는 외형 모델을 갱신하지 않는다.
        #expect(!updates)
    }

    @Test func reportsAmbiguityWhenTwoCandidatesAreIndistinguishable() {
        var associator = TargetAssociator(initialBox: box(x: 500), at: time(0))
        let decision = associator.step(
            candidates: [Candidate(box: box(x: 505), similarity: 0.85), Candidate(box: box(x: 495), similarity: 0.85)], at: time(1))
        #expect(decision == .failed(.ambiguous))
    }

    @Test func bridgesShortGapsThenFails() {
        var associator = TargetAssociator(initialBox: box(x: 500), at: time(0))
        _ = associator.step(candidates: [Candidate(box: box(x: 500), similarity: 0.9)], at: time(1))
        var bridged = 0
        var failed = 0
        for frame in 2...31 {   // 약 1초 동안 검출이 없다.
            switch associator.step(candidates: [], at: time(frame)) {
            case .bridged: bridged += 1
            case .failed(let reason):
                #expect(reason == .lost)
                failed += 1
            case .matched: Issue.record("검출이 없는데 대상을 골랐다")
            }
        }
        // 0.4초(약 12프레임)까지만 잇는다.
        #expect(bridged >= 10 && bridged <= 12)
        #expect(failed == 30 - bridged)
    }

    @Test func recoversFromShortGapAtPredictedPosition() {
        var associator = TargetAssociator(initialBox: box(x: 100), at: time(0))
        for frame in 1...10 {
            _ = associator.step(candidates: [Candidate(box: box(x: 100 + Double(frame) * 10), similarity: 0.9)], at: time(frame))
        }
        for frame in 11...15 { _ = associator.step(candidates: [], at: time(frame)) }
        // 계속 움직였다면 있을 자리에 다시 나타난다.
        let decision = associator.step(candidates: [Candidate(box: box(x: 260), similarity: 0.9)], at: time(16))
        guard case .matched = decision else {
            Issue.record("짧은 공백 뒤에 다시 잡지 못했다: \(decision)")
            return
        }
    }

    @Test func reacquiresOnlyWithDistinctStrongAppearance() {
        var associator = TargetAssociator(initialBox: box(x: 500), at: time(0))
        for frame in 1...30 { _ = associator.step(candidates: [], at: time(frame)) }
        #expect(associator.isLost)

        // 유사도가 기준에 못 미치면 다시 잡지 않는다.
        #expect(associator.step(candidates: [Candidate(box: box(x: 1200), similarity: 0.7)], at: time(31)) == .failed(.lost))
        // 비슷한 후보가 둘이면 고르지 않는다.
        #expect(associator.step(
            candidates: [Candidate(box: box(x: 1200), similarity: 0.95), Candidate(box: box(x: 300), similarity: 0.92)],
            at: time(32)) == .failed(.ambiguous))
        // 뚜렷한 후보가 하나면 멀리 있어도 다시 잡는다.
        let decision = associator.step(
            candidates: [Candidate(box: box(x: 1200), similarity: 0.95), Candidate(box: box(x: 300), similarity: 0.4)], at: time(33))
        guard case .matched(let index, let matched, _, _) = decision else {
            Issue.record("다시 잡지 못했다: \(decision)")
            return
        }
        #expect(index == 0)
        #expect(matched.x == 1200)
        #expect(!associator.isLost)
    }
}

@Suite struct StoredRectTests {
    let stored = PixelSize(width: 1920, height: 1080)

    /// 저장된 방향의 점이 표시 방향에서 어디에 놓이는지. 회전의 정의에서 직접 계산한다.
    private func displayPoint(stored p: PixelPoint, rotation: VideoRotation) -> PixelPoint {
        switch rotation {
        case .none: p
        case .cw90: PixelPoint(x: stored.height - p.y, y: p.x)
        case .cw180: PixelPoint(x: stored.width - p.x, y: stored.height - p.y)
        case .cw270: PixelPoint(x: p.y, y: stored.width - p.x)
        }
    }

    @Test(arguments: VideoRotation.allCases)
    func cornersOfStoredRectMapBackIntoSourceRect(rotation: VideoRotation) {
        let display = rotation.displaySize(forStored: stored)
        let source = PixelRect(x: display.width * 0.1, y: display.height * 0.2, width: display.width * 0.3, height: display.height * 0.25)
        let rect = CoordinateConverter.storedRect(fromSource: source, rotation: rotation, storedSize: stored)
        #expect(rect.x >= 0 && rect.y >= 0 && rect.maxX <= stored.width && rect.maxY <= stored.height)
        #expect(abs(rect.area - source.area) < 1e-6)
        for corner in [PixelPoint(x: rect.x, y: rect.y), PixelPoint(x: rect.maxX, y: rect.maxY), rect.center] {
            let mapped = displayPoint(stored: corner, rotation: rotation)
            #expect(mapped.x >= source.x - 1e-6 && mapped.x <= source.maxX + 1e-6)
            #expect(mapped.y >= source.y - 1e-6 && mapped.y <= source.maxY + 1e-6)
        }
    }

    @Test func confirmedBridgeDoesNotCountAsLostUntilLimit() {
        var associator = TargetAssociator(initialBox: box(x: 500), at: time(0))
        // 외형이 확인되는 동안은 검출이 없어도 잃지 않는다.
        for frame in 1...45 {
            guard case .bridged = associator.step(candidates: [], at: time(frame)) else {
                Issue.record("\(frame)번째 프레임에서 이어지지 않았다")
                return
            }
            associator.confirmBridge()
        }
        #expect(!associator.isLost)
        // 확인으로 이을 수 있는 시간을 넘기면 결국 잃는다.
        for frame in 46...120 {
            _ = associator.step(candidates: [], at: time(frame))
            associator.confirmBridge()
        }
        #expect(associator.isLost)
    }

    @Test func nearbyCandidateWithDifferentAppearanceIsNotTaken() {
        var associator = TargetAssociator(initialBox: box(x: 500), at: time(0))
        // 대상의 검출이 빠지고 옆 사람만 조금 겹쳐 있다. 옮겨 가지 않는다.
        let decision = associator.step(candidates: [Candidate(box: box(x: 560), similarity: 0.7)], at: time(1))
        guard case .bridged = decision else {
            Issue.record("옆 사람으로 넘어갔다: \(decision)")
            return
        }
    }
}
