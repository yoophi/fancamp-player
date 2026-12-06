import FanCamCore
import Vision

/// Vision의 `TrackObjectRequest`로 대상 한 명을 추적한다.
///
/// 범용 객체 추적기다. 사람 전용이 아니며 가림 뒤 복구나 재식별을 보장하지 않는다.
public actor VisionObjectTracker: PersonTracker {
    public nonisolated let version = "vision.track-object.r2"
    private var request: TrackObjectRequest?

    public init() {}

    public func start(target: TrackingTarget, in frame: PixelBufferFrame) async throws {
        let unit = CoordinateConverter.visionRect(fromSource: target.initialBox, sourceSize: frame.displaySize)
        let seed = DetectedObjectObservation(
            boundingBox: NormalizedRect(x: unit.x, y: unit.y, width: unit.width, height: unit.height))
        let request = TrackObjectRequest(detectedObject: seed)
        self.request = request
        // 시작 프레임을 한 번 넣어 추적기가 대상의 모습을 잡게 한다.
        _ = try await perform(request, on: frame)
    }

    public func track(in frame: PixelBufferFrame) async throws -> TrackingStep {
        guard let request else { return .failed(.lost) }
        guard let observation = try await perform(request, on: frame) else { return .failed(.lost) }
        let box = observation.boundingBox.cgRect
        return .tracked(TrackingObservation(
            timestamp: frame.timestamp,
            boundingBox: CoordinateConverter.sourceRect(
                fromVision: UnitRect(x: box.origin.x, y: box.origin.y, width: box.width, height: box.height),
                sourceSize: frame.displaySize),
            confidence: Double(observation.confidence)))
    }

    public func finish() {
        request = nil
    }

    private func perform(_ request: TrackObjectRequest, on frame: PixelBufferFrame) async throws -> DetectedObjectObservation? {
        // 같은 요청 인스턴스를 프레임마다 다시 실행해 상태를 이어 간다.
        let handler = frame.pixelBuffer.withUnsafeBuffer { ImageRequestHandler($0, orientation: frame.orientation) }
        return try await handler.perform(request)
    }
}
