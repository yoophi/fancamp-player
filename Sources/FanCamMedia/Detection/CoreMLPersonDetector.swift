import CoreML
import FanCamCore
import Foundation
import Vision

/// Core ML 물체 검출 모델로 인물을 찾는다.
///
/// 모델은 겹친 박스를 걸러 내는 단계까지 포함한 것이어야 한다(Vision이 `RecognizedObjectObservation`을 돌려주는 형태).
/// `Tools/detector/convert.sh`가 그런 패키지를 만든다. 모델 파일은 앱에 들어 있지 않고 실행할 때 경로로 받는다.
public struct CoreMLPersonDetector: PersonDetector {
    public let version: String
    /// 이 값보다 신뢰도가 낮은 박스는 버린다.
    public var minimumConfidence: Double
    private let container: CoreMLModelContainer
    /// 사람으로 볼 레이블.
    private let personLabel = "person"

    /// - Parameter modelURL: `.mlpackage`, `.mlmodel` 또는 컴파일된 `.mlmodelc`.
    /// - Parameter computeUnits: 모델을 돌릴 장치. 기본은 Core ML이 고르게 두는 `.all`이다.
    public init(modelURL: URL, minimumConfidence: Double = 0.3, computeUnits: MLComputeUnits = .all) async throws {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw FanCamMediaError.modelNotFound(modelURL)
        }
        let compiled = try await Self.compiledModel(for: modelURL)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let model = try MLModel(contentsOf: compiled, configuration: configuration)
        container = try CoreMLModelContainer(model: model)
        self.minimumConfidence = minimumConfidence
        version = "coreml.\(modelURL.deletingPathExtension().lastPathComponent)"
    }

    /// 결과는 왼쪽에서 오른쪽 순서다.
    public func detect(in frame: PixelBufferFrame) async throws -> [PersonDetection] {
        var request = CoreMLRequest(model: container)
        // 프레임 전체를 비율을 유지한 채 모델 입력에 맞춘다. 잘라 내면 화면 가장자리의 사람을 놓친다.
        request.cropAndScaleAction = .scaleToFit
        let handler = frame.pixelBuffer.withUnsafeBuffer { ImageRequestHandler($0, orientation: frame.orientation) }
        let observations = try await handler.perform(request)
        return observations
            .compactMap { $0 as? RecognizedObjectObservation }
            .filter { $0.labels.first?.identifier == personLabel && Double($0.confidence) >= minimumConfidence }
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

    /// 모델을 컴파일해 캐시 폴더에 둔다. 같은 파일을 다시 쓰면 컴파일하지 않는다.
    private static func compiledModel(for url: URL) async throws -> URL {
        if url.pathExtension == "mlmodelc" { return url }
        let fileManager = FileManager.default
        let modified = (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let caches = try fileManager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("fancam/models", isDirectory: true)
        let cached = caches.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(Int(modified)).mlmodelc")
        if fileManager.fileExists(atPath: cached.path) { return cached }
        try fileManager.createDirectory(at: caches, withIntermediateDirectories: true)
        let compiled = try await MLModel.compileModel(at: url)
        try? fileManager.removeItem(at: cached)
        try fileManager.moveItem(at: compiled, to: cached)
        return cached
    }
}
