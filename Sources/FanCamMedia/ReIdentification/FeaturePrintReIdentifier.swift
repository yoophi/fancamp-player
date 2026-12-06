import FanCamCore
import Vision

/// Vision의 `GenerateImageFeaturePrintRequest`로 박스 영역의 임베딩을 만든다.
///
/// 범용 이미지 임베딩이다. 사람 재식별용으로 학습된 모델이 아니다.
public struct FeaturePrintReIdentifier: PersonReIdentifier {
    public init() {}

    public func describe(_ box: PixelRect, in frame: PixelBufferFrame) async throws -> FeaturePrintObservation {
        var request = GenerateImageFeaturePrintRequest()
        let unit = CoordinateConverter.visionRect(fromSource: box, sourceSize: frame.displaySize)
        request.regionOfInterest = NormalizedRect(
            x: max(0, unit.x), y: max(0, unit.y), width: min(1 - max(0, unit.x), unit.width), height: min(1 - max(0, unit.y), unit.height))
        let handler = frame.pixelBuffer.withUnsafeBuffer { ImageRequestHandler($0, orientation: frame.orientation) }
        return try await handler.perform(request)
    }

    /// 임베딩 거리를 0~1의 유사도로 바꾼다. 거리가 0이면 1이다.
    public func similarity(_ a: FeaturePrintObservation, _ b: FeaturePrintObservation) -> Double {
        guard let distance = try? a.distance(to: b) else { return 0 }
        return 1 / (1 + distance)
    }
}
