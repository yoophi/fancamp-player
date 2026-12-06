import Foundation

/// 여러 대상을 함께 추적한다. 대상마다 `TargetAssociator`를 하나씩 두고, 한 검출을 두 대상이 함께 가져가지 못하게 한다.
///
/// 대상 하나의 판단 규칙은 `TargetAssociator`와 같다. 여기서는 다툼만 푼다.
/// 두 대상이 같은 검출을 고르면 외형 유사도가 높은 쪽이 가져가고, 진 쪽은 그 검출을 빼고 다시 판단한다.
/// 그래서 진 쪽은 다른 검출을 고르거나, 예측한 위치로 잇거나, 실패로 남는다.
public struct MultiTargetAssociator: Sendable {
    public private(set) var targets: [TargetAssociator]

    public init(targets: [TargetAssociator]) {
        self.targets = targets
    }

    /// - Parameters:
    ///   - boxes: 이 프레임에서 검출한 박스들.
    ///   - similarity: `similarity[대상][검출]`. 그 대상과 그 검출의 외형 유사도.
    /// - Returns: 대상마다의 판단. `.matched`의 `index`는 `boxes`의 번호다.
    public mutating func step(boxes: [PixelRect], similarity: [[Double]], at timestamp: VideoTimestamp) -> [TargetAssociator.Decision] {
        precondition(similarity.count == targets.count)
        var decisions = [TargetAssociator.Decision?](repeating: nil, count: targets.count)
        var stepped = targets
        /// 검출 번호 → 그 검출을 가져간 대상과 유사도.
        var claimed: [Int: (target: Int, similarity: Double)] = [:]
        var unresolved = Array(targets.indices)

        // 한 번 돌 때마다 적어도 한 대상이 확정되므로 대상 수만큼 돌면 끝난다.
        for _ in 0...targets.count where !unresolved.isEmpty {
            var proposals: [Int: [(target: Int, similarity: Double, state: TargetAssociator, decision: TargetAssociator.Decision)]] = [:]
            var settled: [Int] = []
            for target in unresolved {
                // 다른 대상이 이미 가져간 검출은 후보에서 뺀다.
                let available = boxes.indices.filter { claimed[$0] == nil }
                let candidates = available.map { TargetAssociator.Candidate(box: boxes[$0], similarity: similarity[target][$0]) }
                var state = targets[target]
                let decision = state.step(candidates: candidates, at: timestamp)
                if case .matched(let index, let box, let value, let updates) = decision {
                    let original = available[index]
                    proposals[original, default: []].append(
                        (target, value, state, .matched(index: original, box: box, similarity: value, updatesModel: updates)))
                } else {
                    stepped[target] = state
                    decisions[target] = decision
                    settled.append(target)
                }
            }
            for (index, contenders) in proposals {
                guard let winner = contenders.max(by: { $0.similarity < $1.similarity }) else { continue }
                // 다투는 상대가 있었으면 박스에 남의 모습이 섞였을 수 있으므로 외형 모델을 갱신하지 않는다.
                var decision = winner.decision
                if contenders.count > 1, case .matched(let i, let box, let value, _) = decision {
                    decision = .matched(index: i, box: box, similarity: value, updatesModel: false)
                }
                claimed[index] = (winner.target, winner.similarity)
                stepped[winner.target] = winner.state
                decisions[winner.target] = decision
                settled.append(winner.target)
            }
            unresolved.removeAll { settled.contains($0) }
        }
        targets = stepped
        return decisions.map { $0 ?? .failed(.ambiguous) }
    }

    /// 직전 `step`에서 `.bridged`였던 대상의 예측 위치에 그 대상의 외형이 그대로 있을 때 부른다.
    public mutating func confirmBridge(target: Int) {
        targets[target].confirmBridge()
    }
}
