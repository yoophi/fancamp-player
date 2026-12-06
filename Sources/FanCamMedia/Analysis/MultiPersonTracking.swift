import FanCamCore
import Foundation

/// 한 프레임에서 고른 여러 사람을 한 번의 분석으로 함께 추적한다.
///
/// 프레임마다 검출과 외형 요약을 한 번만 하고 모든 대상이 나눠 쓴다. 대상을 바꾸려면 결과에서 다른 경로를 고르면 되고
/// 다시 분석하지 않는다. 판단 규칙은 대상 하나를 추적할 때와 같고, 한 검출을 두 대상이 가져가지 못하게만 한다.
public struct MultiPersonTracking: Sendable {
    public let detector: AnyPersonDetector
    public var configuration: TargetAssociator.Configuration
    public var sampleInterval: Double

    public init(detector: AnyPersonDetector, configuration: TargetAssociator.Configuration = .init(), sampleInterval: Double = 0.1) {
        self.detector = detector
        self.configuration = configuration
        self.sampleInterval = max(0, sampleInterval)
        self.configuration.bridgeSeconds = max(configuration.bridgeSeconds, 3 * self.sampleInterval)
    }

    public var engine: EngineVersion {
        EngineVersion(detector: detector.version, tracker: "multi." + AppearanceAssociationTracker(detector: detector).version, schema: 2)
    }

    /// - Parameters:
    ///   - seeds: 추적할 사람들. 모두 같은 프레임(`span.start`)의 박스여야 한다. 순서가 Tracking ID다.
    ///   - span: 추적할 구간. 지정한 프레임에서 시작한다.
    /// - Returns: 대상마다의 경로. 순서는 `seeds`와 같고 `target.trackID`가 번호다.
    public func track(
        seeds: [PixelRect], in span: TimeSpan, video: URL, progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> [TrackingTrajectory] {
        let provider = AssetReaderFrameProvider(url: video)
        let reidentifier = AppearanceAssociationTracker.makeReIdentifier()
        let updateRate: Float = 0.1
        var builders: [TrajectoryBuilder] = []
        var anchors: [ColorHistogramReIdentifier.Descriptor] = []
        var models: [ColorHistogramReIdentifier.Descriptor] = []
        var associator: MultiTargetAssociator?
        var lastTaken: VideoTimestamp?
        let length = max(span.duration, 0.001)

        for try await frame in provider.frames(in: span) {
            try Task.checkCancellation()
            guard frame.timestamp >= span.start, frame.timestamp < span.end else { continue }
            if sampleInterval > 0, let lastTaken, frame.timestamp.seconds(since: lastTaken) < sampleInterval - 0.004 { continue }
            lastTaken = frame.timestamp

            guard var current = associator else {
                // 첫 프레임. 고른 박스의 외형을 기준으로 삼는다.
                for (index, box) in seeds.enumerated() {
                    let descriptor = try await reidentifier.describe(box, in: frame)
                    anchors.append(descriptor)
                    models.append(descriptor)
                    var builder = TrajectoryBuilder(target: TrackingTarget(trackID: index, selectedAt: frame.timestamp, initialBox: box))
                    builder.append(.tracked(TrackingObservation(timestamp: frame.timestamp, boundingBox: box, confidence: 1)), at: frame.timestamp)
                    builders.append(builder)
                }
                associator = MultiTargetAssociator(
                    targets: seeds.map { TargetAssociator(initialBox: $0, at: frame.timestamp, configuration: configuration) })
                continue
            }

            let detections = try await detector.detect(in: frame)
            var descriptors: [ColorHistogramReIdentifier.Descriptor] = []
            for detection in detections {
                descriptors.append(try await reidentifier.describe(detection.boundingBox, in: frame))
            }
            // 갱신한 모델과 처음 외형 중 낮은 쪽을 쓴다.
            let similarity = seeds.indices.map { target in
                descriptors.map { min(reidentifier.similarity(models[target], $0), reidentifier.similarity(anchors[target], $0)) }
            }
            let decisions = current.step(boxes: detections.map(\.boundingBox), similarity: similarity, at: frame.timestamp)
            for (target, decision) in decisions.enumerated() {
                switch decision {
                case .matched(let index, let box, let value, let updatesModel):
                    if updatesModel { models[target] = models[target].blended(with: descriptors[index], rate: updateRate) }
                    builders[target].append(
                        .tracked(TrackingObservation(timestamp: frame.timestamp, boundingBox: box, confidence: value)), at: frame.timestamp)
                case .bridged(let box):
                    // 검출이 빠진 프레임이면 예측한 자리에 그 사람의 외형이 그대로 있는지 본다.
                    let descriptor = try await reidentifier.describe(box, in: frame)
                    let value = min(reidentifier.similarity(models[target], descriptor), reidentifier.similarity(anchors[target], descriptor))
                    if value >= configuration.minimumSimilarity { current.confirmBridge(target: target) }
                    builders[target].append(
                        .tracked(TrackingObservation(timestamp: frame.timestamp, boundingBox: box, confidence: 0.5)), at: frame.timestamp)
                case .failed(let reason):
                    builders[target].append(.failed(reason), at: frame.timestamp)
                }
            }
            associator = current
            progress(min(1, frame.timestamp.seconds(since: span.start) / length))
        }
        return builders.indices.map { builders[$0].finish(end: span.end) }
    }
}
