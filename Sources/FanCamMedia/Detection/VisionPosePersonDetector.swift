import FanCamCore
import Vision

/// Vision의 `DetectHumanBodyPoseRequest`로 관절을 찾고, 관절을 감싸는 박스를 인물 박스로 쓴다.
///
/// 관절은 몸의 중심선에 있으므로 박스가 실제 윤곽보다 작다. `padding`만큼 넓힌다.
public struct VisionPosePersonDetector: PersonDetector {
    /// 이 신뢰도 이상인 관절만 쓴다.
    public var minimumJointConfidence: Float
    /// 박스로 인정할 최소 관절 수.
    public var minimumJointCount: Int
    /// 박스의 가로와 세로를 각각 이 비율만큼 넓힌다.
    public var padding: Double

    public init(minimumJointConfidence: Float = 0.2, minimumJointCount: Int = 5, padding: Double = 0.15) {
        self.minimumJointConfidence = minimumJointConfidence
        self.minimumJointCount = minimumJointCount
        self.padding = padding
    }

    public var version: String { "vision.body-pose.r2" }

    /// 결과는 왼쪽에서 오른쪽 순서다.
    public func detect(in frame: PixelBufferFrame) async throws -> [PersonDetection] {
        let request = DetectHumanBodyPoseRequest()
        let handler = frame.pixelBuffer.withUnsafeBuffer { ImageRequestHandler($0, orientation: frame.orientation) }
        let observations = try await handler.perform(request)
        let size = frame.displaySize
        return observations
            .compactMap { observation -> PersonDetection? in
                let joints = observation.allJoints().values.filter { $0.confidence >= minimumJointConfidence }
                guard joints.count >= minimumJointCount else { return nil }
                let xs = joints.map { Double($0.location.x) }
                let ys = joints.map { Double($0.location.y) }
                var rect = UnitRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                rect.x -= rect.width * padding / 2
                rect.y -= rect.height * padding / 2
                rect.width *= 1 + padding
                rect.height *= 1 + padding
                let box = CoordinateConverter.sourceRect(fromVision: rect, sourceSize: size)
                // 화면 밖으로 넓어진 부분을 잘라 낸다.
                guard let clipped = box.intersection(PixelRect(x: 0, y: 0, width: size.width, height: size.height)) else { return nil }
                let confidence = joints.map { Double($0.confidence) }.reduce(0, +) / Double(joints.count)
                return PersonDetection(timestamp: frame.timestamp, boundingBox: clipped, confidence: confidence)
            }
            .sorted { $0.boundingBox.midX < $1.boundingBox.midX }
    }
}
