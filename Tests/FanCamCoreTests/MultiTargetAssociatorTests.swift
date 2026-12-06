import Testing
@testable import FanCamCore

@Suite struct MultiTargetAssociatorTests {
    private func time(_ seconds: Double) -> VideoTimestamp { VideoTimestamp(seconds: seconds, timescale: 600) }
    private func box(_ x: Double) -> PixelRect { PixelRect(x: x, y: 100, width: 100, height: 300) }

    private func make(_ xs: [Double]) -> MultiTargetAssociator {
        MultiTargetAssociator(targets: xs.map { TargetAssociator(initialBox: box($0), at: time(0)) })
    }

    private func matchedIndex(_ decision: TargetAssociator.Decision) -> Int? {
        if case .matched(let index, _, _, _) = decision { return index }
        return nil
    }

    @Test func eachTargetTakesItsOwnDetection() {
        var associator = make([100, 500])
        // 검출 순서가 대상 순서와 반대다.
        let decisions = associator.step(boxes: [box(505), box(105)], similarity: [[0.2, 0.9], [0.9, 0.2]], at: time(0.1))
        #expect(matchedIndex(decisions[0]) == 1)
        #expect(matchedIndex(decisions[1]) == 0)
    }

    @Test func oneDetectionIsNotSharedByTwoTargets() {
        // 두 대상이 가까이 붙어 있고 검출은 하나뿐이다. 둘 다 그 검출과 겹치고 외형도 맞는다.
        var associator = make([100, 130])
        let decisions = associator.step(boxes: [box(115)], similarity: [[0.80], [0.90]], at: time(0.1))
        #expect(matchedIndex(decisions[1]) == 0)
        #expect(matchedIndex(decisions[0]) == nil)
        // 진 쪽은 다른 사람으로 넘어가지 않고 예측한 자리로 잇는다.
        if case .bridged = decisions[0] {} else { Issue.record("진 쪽이 \(decisions[0])이다") }
        // 다퉜으므로 이긴 쪽도 외형 모델을 갱신하지 않는다.
        if case .matched(_, _, _, let updates) = decisions[1] { #expect(!updates) }
    }

    @Test func loserTakesItsSecondChoice() {
        // 대상 0은 검출 0과 1에 모두 겹치고 0을 더 좋아한다. 대상 1은 검출 0만 겹치고 외형이 더 잘 맞는다.
        var associator = make([100, 60])
        let decisions = associator.step(
            boxes: [box(80), box(130)], similarity: [[0.85, 0.80], [0.95, 0.10]], at: time(0.1))
        #expect(matchedIndex(decisions[1]) == 0)
        #expect(matchedIndex(decisions[0]) == 1)
    }

    @Test func targetWithoutDetectionFailsAfterBridge() {
        var associator = make([100, 900])
        var last: [TargetAssociator.Decision] = []
        for step in 1...8 {
            last = associator.step(boxes: [box(100)], similarity: [[0.9], [0.1]], at: time(Double(step) * 0.1))
        }
        #expect(matchedIndex(last[0]) == 0)
        #expect(last[1] == .failed(.lost))
    }
}
