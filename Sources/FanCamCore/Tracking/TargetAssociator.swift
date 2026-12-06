import Foundation

/// 프레임마다의 검출 결과 중에서 추적 대상을 고른다. 순수 계산이며 영상을 보지 않는다.
///
/// 위치(예측한 박스와의 IoU)와 외형(대상과의 유사도)을 함께 본다.
/// - 대상 근처에 있고 외형이 맞는 검출이 있으면 그것을 대상으로 본다.
/// - 없으면 잠깐은 예측한 위치로 잇고(`bridgeSeconds`), 그 뒤로는 실패로 본다.
/// - 실패 중에는 화면 전체에서 외형이 뚜렷하게 맞는 검출이 하나일 때만 다시 잡는다.
///
/// 확신이 없으면 다른 인물로 넘어가지 않고 실패를 돌려준다.
public struct TargetAssociator: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// 예측한 박스와 이만큼은 겹쳐야 근처에 있는 것으로 본다.
        public var gateIoU: Double = 0.3
        /// 근처에 있는 검출을 대상으로 인정할 최소 외형 유사도.
        public var minimumSimilarity: Double = 0.75
        /// 실패 중에 다시 잡을 때 필요한 최소 외형 유사도.
        public var reacquireSimilarity: Double = 0.82
        /// 가장 좋은 후보와 그다음 후보의 점수 차가 이보다 작으면 구분할 수 없다고 본다.
        public var ambiguityMargin: Double = 0.08
        /// 검출을 놓쳤을 때 예측한 위치로 이어 갈 최대 시간(초).
        public var bridgeSeconds: Double = 0.4
        /// 검출 없이 예측한 자리의 외형만 확인하며 이어 갈 수 있는 최대 시간(초).
        public var verifiedBridgeSeconds: Double = 2.0
        /// 점수에서 외형이 차지하는 비중. 나머지는 위치다.
        public var appearanceWeight: Double = 0.5
        /// 속도 추정의 시간 상수(초).
        public var velocityTimeConstant: Double = 0.2

        public init() {}
    }

    public struct Candidate: Sendable, Equatable {
        public var box: PixelRect
        /// 대상과의 외형 유사도. 0에서 1 사이다.
        public var similarity: Double

        public init(box: PixelRect, similarity: Double) {
            self.box = box
            self.similarity = similarity
        }
    }

    public enum Decision: Sendable, Equatable {
        /// 검출 하나를 대상으로 골랐다. `updatesModel`이 참이면 외형 모델을 갱신해도 된다.
        case matched(index: Int, box: PixelRect, similarity: Double, updatesModel: Bool)
        /// 검출을 놓쳐 예측한 위치로 이었다.
        case bridged(box: PixelRect)
        case failed(TrackingFailure.Reason)
    }

    public var configuration: Configuration
    public private(set) var lastBox: PixelRect
    public private(set) var lastTimestamp: VideoTimestamp
    /// 박스 중심의 속도(초당 픽셀).
    public private(set) var velocity = PixelPoint(x: 0, y: 0)
    /// 마지막으로 검출과 맞은 뒤 지난 시간(초).
    public private(set) var secondsSinceMatch = 0.0

    public init(initialBox: PixelRect, at timestamp: VideoTimestamp, configuration: Configuration = Configuration()) {
        self.configuration = configuration
        lastBox = initialBox
        lastTimestamp = timestamp
    }

    /// 외형 확인으로 이어 온 시간(초). 검출과 맞으면 0으로 돌아간다.
    public private(set) var verifiedBridgeTime = 0.0
    private var lastStepSeconds = 0.0

    /// 직전 `step`이 `.bridged`였고 예측한 자리의 외형이 대상과 맞을 때 부른다.
    /// 그 프레임을 놓친 시간으로 세지 않는다. `verifiedBridgeSeconds`를 넘으면 더는 받아 주지 않는다.
    public mutating func confirmBridge() {
        guard verifiedBridgeTime + lastStepSeconds <= configuration.verifiedBridgeSeconds else { return }
        verifiedBridgeTime += lastStepSeconds
        secondsSinceMatch = max(0, secondsSinceMatch - lastStepSeconds)
    }

    public var isLost: Bool { secondsSinceMatch > configuration.bridgeSeconds }

    public mutating func step(candidates: [Candidate], at timestamp: VideoTimestamp) -> Decision {
        let dt = max(0, timestamp.seconds(since: lastTimestamp))
        lastTimestamp = timestamp
        lastStepSeconds = dt
        let wasLost = isLost

        // 잃은 상태에서는 예측을 믿지 않는다. 마지막으로 본 자리를 기준으로 한다.
        let predicted = wasLost ? lastBox : PixelRect(
            x: lastBox.x + velocity.x * dt, y: lastBox.y + velocity.y * dt, width: lastBox.width, height: lastBox.height)

        let decision = wasLost ? reacquire(candidates) : associate(candidates, predicted: predicted)
        switch decision {
        case .matched(_, let box, _, _):
            if !wasLost, dt > 0 {
                // 순간 속도를 시간 기준 EMA로 누적한다.
                let alpha = 1 - exp(-dt / configuration.velocityTimeConstant)
                let instant = PixelPoint(x: (box.midX - lastBox.midX) / dt, y: (box.midY - lastBox.midY) / dt)
                velocity = PixelPoint(x: velocity.x + alpha * (instant.x - velocity.x), y: velocity.y + alpha * (instant.y - velocity.y))
            } else {
                velocity = PixelPoint(x: 0, y: 0)
            }
            lastBox = box
            secondsSinceMatch = 0
            verifiedBridgeTime = 0
            return decision
        case .bridged, .failed:
            secondsSinceMatch += dt
            if isLost { return wasLost ? decision : .failed(.lost) }
            if case .failed = decision { return decision }
            lastBox = predicted
            // 검출 없이 오래 외삽하면 박스가 대상을 지나쳐 흘러간다. 놓친 동안에는 속도를 빠르게 줄인다.
            let decay = exp(-dt / configuration.velocityTimeConstant)
            velocity = PixelPoint(x: velocity.x * decay, y: velocity.y * decay)
            return .bridged(box: predicted)
        }
    }

    /// 예측한 위치 근처의 검출 중에서 고른다.
    private func associate(_ candidates: [Candidate], predicted: PixelRect) -> Decision {
        let weight = configuration.appearanceWeight
        let scored = candidates.enumerated()
            .map { (index: $0.offset, candidate: $0.element, iou: predicted.iou($0.element.box)) }
            .filter { $0.iou >= configuration.gateIoU }
            .map { (index: $0.index, candidate: $0.candidate, iou: $0.iou, score: (1 - weight) * $0.iou + weight * $0.candidate.similarity) }
            .sorted { $0.score > $1.score }
        guard let best = scored.first else { return .bridged(box: predicted) }
        // 근처에 있지만 외형이 다르면 다른 사람이 그 자리에 온 것이다.
        guard best.candidate.similarity >= configuration.minimumSimilarity else { return .bridged(box: predicted) }
        if scored.count > 1, best.score - scored[1].score < configuration.ambiguityMargin,
           scored[1].candidate.similarity >= configuration.minimumSimilarity {
            return .failed(.ambiguous)
        }
        // 다른 검출과 많이 겹치면 박스 안에 남의 모습이 섞이므로 외형 모델을 갱신하지 않는다.
        let overlapsOthers = candidates.enumerated().contains { $0.offset != best.index && $0.element.box.iou(best.candidate.box) > 0.2 }
        return .matched(index: best.index, box: best.candidate.box, similarity: best.candidate.similarity, updatesModel: !overlapsOthers)
    }

    /// 화면 전체에서 외형이 뚜렷하게 맞는 검출이 하나일 때만 다시 잡는다.
    private func reacquire(_ candidates: [Candidate]) -> Decision {
        let sorted = candidates.enumerated().sorted { $0.element.similarity > $1.element.similarity }
        guard let best = sorted.first, best.element.similarity >= configuration.reacquireSimilarity else { return .failed(.lost) }
        if sorted.count > 1, best.element.similarity - sorted[1].element.similarity < configuration.ambiguityMargin {
            return .failed(.ambiguous)
        }
        return .matched(index: best.offset, box: best.element.box, similarity: best.element.similarity, updatesModel: false)
    }
}
