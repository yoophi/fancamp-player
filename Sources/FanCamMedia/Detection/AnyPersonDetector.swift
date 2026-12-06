import FanCamCore

/// 검출 방식을 실행 시점에 고를 수 있게 감싼다.
public struct AnyPersonDetector: PersonDetector {
    public let version: String
    private let body: @Sendable (PixelBufferFrame) async throws -> [PersonDetection]

    public init<Detector: PersonDetector>(_ detector: Detector) where Detector.Frame == PixelBufferFrame {
        version = detector.version
        body = { try await detector.detect(in: $0) }
    }

    public func detect(in frame: PixelBufferFrame) async throws -> [PersonDetection] {
        try await body(frame)
    }
}
