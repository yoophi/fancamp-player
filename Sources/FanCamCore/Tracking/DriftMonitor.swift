import Foundation

/// 추적 박스가 대상에서 벗어났는지를 검출 결과와 대조해 판단한다.
///
/// 검출기는 사람을 놓칠 수 있으므로 한 번 어긋났다고 바로 실패로 보지 않는다.
/// 검출된 사람이 있는데도 추적 박스와 겹치는 검출이 없는 일이 `patience`번 이어지면 벗어난 것으로 본다.
/// 검출된 사람이 하나도 없으면 판단할 근거가 없으므로 상태를 바꾸지 않는다.
public struct DriftMonitor: Sendable {
    public enum Evidence: Sendable, Equatable {
        /// 추적 박스와 겹치는 검출이 있다.
        case confirmed(iou: Double)
        /// 검출은 있지만 추적 박스와 겹치는 것이 없다.
        case unconfirmed(bestIoU: Double)
        /// 검출이 없어 판단할 수 없다.
        case none
    }

    public var minimumIoU: Double
    public var patience: Int
    public private(set) var consecutiveUnconfirmed = 0

    public init(minimumIoU: Double = 0.3, patience: Int = 3) {
        self.minimumIoU = minimumIoU
        self.patience = max(1, patience)
    }

    /// 벗어난 것으로 판단한 상태인지.
    public var isDrifted: Bool { consecutiveUnconfirmed >= patience }

    public func evidence(for box: PixelRect, among detections: [PersonDetection]) -> Evidence {
        guard let best = detections.map({ box.iou($0.boundingBox) }).max() else { return .none }
        return best >= minimumIoU ? .confirmed(iou: best) : .unconfirmed(bestIoU: best)
    }

    @discardableResult
    public mutating func check(_ box: PixelRect, against detections: [PersonDetection]) -> Evidence {
        let evidence = evidence(for: box, among: detections)
        switch evidence {
        case .confirmed: consecutiveUnconfirmed = 0
        case .unconfirmed: consecutiveUnconfirmed += 1
        case .none: break
        }
        return evidence
    }
}
