import FanCamCore
import Vision

/// Vision의 `DetectHumanRectanglesRequest`로 인물을 찾는다.
public struct VisionPersonDetector: PersonDetector {
    /// true면 상반신만, false면 전신 박스를 찾는다.
    public var upperBodyOnly: Bool

    public init(upperBodyOnly: Bool = false) {
        self.upperBodyOnly = upperBodyOnly
    }

    public var version: String { "vision.human-rectangles.r2.\(upperBodyOnly ? "upper" : "full")" }

    /// 결과는 왼쪽에서 오른쪽 순서다.
    public func detect(in frame: PixelBufferFrame) async throws -> [PersonDetection] {
        var request = DetectHumanRectanglesRequest()
        request.upperBodyOnly = upperBodyOnly
        // 방향을 알려 주면 Vision이 표시 방향 기준의 정규화 좌표로 결과를 준다.
        let handler = frame.pixelBuffer.withUnsafeBuffer { ImageRequestHandler($0, orientation: frame.orientation) }
        let observations = try await handler.perform(request)
        return observations
            .map { observation in
                let box = observation.boundingBox.cgRect
                return PersonDetection(
                    timestamp: frame.timestamp,
                    boundingBox: CoordinateConverter.sourceRect(
                        fromVision: UnitRect(x: box.origin.x, y: box.origin.y, width: box.width, height: box.height),
                        sourceSize: frame.displaySize),
                    confidence: Double(observation.confidence))
            }
            .sorted { $0.boundingBox.midX < $1.boundingBox.midX }
    }
}
