import FanCamCore
import Foundation

/// 매 프레임 검출한 인물 중에서 위치와 옷 색으로 대상을 고른다.
///
/// 판단은 `TargetAssociator`가 하고, 이 타입은 검출과 외형 요약을 공급한다.
public actor AppearanceAssociationTracker: PersonTracker {
    public nonisolated let version: String
    private let detector: AnyPersonDetector
    /// Cb, Cr을 32칸으로 나누고 몸통을 위아래 3띠로 나눈다. 한 덩어리로 보면 흰 옷을 입은 댄서와 구분되지 않았다.
    ///  8칸으로는 비슷한 옷을 입은 멤버가 구분되지 않았다(tracking-strategy.md의 측정).
    private let reidentifier = AppearanceAssociationTracker.makeReIdentifier()

    /// 추적에 쓰는 외형 요약 방식. 과거 방향 추적도 같은 것을 쓴다.
    public static func makeReIdentifier() -> ColorHistogramReIdentifier {
        ColorHistogramReIdentifier(chromaBins: 32, bands: 3)
    }
    private let configuration: TargetAssociator.Configuration
    /// 외형 모델을 갱신할 때 새 관측을 섞는 비율.
    private let modelUpdateRate: Float = 0.1

    private var associator: TargetAssociator?
    /// 천천히 갱신하는 외형 모델.
    private var model: ColorHistogramReIdentifier.Descriptor?
    /// 사용자가 고른 순간의 외형. 갱신하지 않는다. 모델이 남의 모습으로 흘러가는 것을 막는 기준이다.
    private var anchor: ColorHistogramReIdentifier.Descriptor?
    /// 가장 최근 프레임의 검출 결과. 스냅샷에 쓴다.
    public private(set) var lastDetections: [PersonDetection] = []

    /// 프레임마다 후보와 판단을 출력한다. 임계값을 정할 때 쓴다.
    private let traces = ProcessInfo.processInfo.environment["FANCAM_TRACE"] != nil

    public init(detector: AnyPersonDetector, configuration: TargetAssociator.Configuration = .init()) {
        self.detector = detector
        self.configuration = configuration
        version = "association.color-histogram.3+\(detector.version)"
    }

    public func start(target: TrackingTarget, in frame: PixelBufferFrame) async throws {
        let descriptor = try await reidentifier.describe(target.initialBox, in: frame)
        model = descriptor
        anchor = descriptor
        associator = TargetAssociator(initialBox: target.initialBox, at: frame.timestamp, configuration: configuration)
    }

    public func track(in frame: PixelBufferFrame) async throws -> TrackingStep {
        guard var associator, let model, let anchor else { return .failed(.lost) }
        let detections = try await detector.detect(in: frame)
        lastDetections = detections

        var descriptors: [ColorHistogramReIdentifier.Descriptor] = []
        var candidates: [TargetAssociator.Candidate] = []
        for detection in detections {
            let descriptor = try await reidentifier.describe(detection.boundingBox, in: frame)
            descriptors.append(descriptor)
            // 갱신한 모델과 처음 외형 중 낮은 쪽을 쓴다. 둘 다 맞아야 대상으로 본다.
            let similarity = min(reidentifier.similarity(model, descriptor), reidentifier.similarity(anchor, descriptor))
            candidates.append(.init(box: detection.boundingBox, similarity: similarity))
        }

        let before = associator.lastBox
        let decision = associator.step(candidates: candidates, at: frame.timestamp)
        // 검출이 깜빡여 놓친 프레임이면, 예측한 자리에 대상의 외형이 그대로 있는지 직접 본다.
        if case .bridged(let box) = decision {
            let descriptor = try await reidentifier.describe(box, in: frame)
            let similarity = min(reidentifier.similarity(model, descriptor), reidentifier.similarity(anchor, descriptor))
            if similarity >= configuration.minimumSimilarity { associator.confirmBridge() }
            if traces { print(String(format: "  bridge sim%.2f", similarity)) }
        }
        if traces {
            let list = candidates.map { String(format: "(x%.0f iou%.2f sim%.2f)", $0.box.midX, before.iou($0.box), $0.similarity) }.joined(separator: " ")
            print(String(format: "%.2f", frame.timestamp.seconds), "last x\(Int(before.midX))", list, "->", decision.summary)
        }
        self.associator = associator
        switch decision {
        case .matched(let index, let box, let similarity, let updatesModel):
            if updatesModel {
                self.model = model.blended(with: descriptors[index], rate: modelUpdateRate)
            }
            return .tracked(TrackingObservation(timestamp: frame.timestamp, boundingBox: box, confidence: similarity))
        case .bridged(let box):
            // 검출 없이 예측으로 이은 프레임이다. 신뢰도를 낮게 적어 구분한다.
            return .tracked(TrackingObservation(timestamp: frame.timestamp, boundingBox: box, confidence: 0.5))
        case .failed(let reason):
            return .failed(reason)
        }
    }

    public func finish() {
        associator = nil
        model = nil
        anchor = nil
    }
}

private extension TargetAssociator.Decision {
    var summary: String {
        switch self {
        case .matched(_, let box, let similarity, let updates): String(format: "matched x%.0f sim%.2f%@", box.midX, similarity, updates ? " +model" : "")
        case .bridged(let box): String(format: "bridged x%.0f", box.midX)
        case .failed(let reason): "failed \(reason)"
        }
    }
}
