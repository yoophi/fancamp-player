import ArgumentParser
import CoreML
import FanCamCore
import FanCamMedia
import Foundation

enum DetectorKind: String, ExpressibleByArgument, CaseIterable {
    case full, upper, pose, model
}

/// 검출 방식을 고르는 공통 옵션.
struct DetectorOptions: ParsableArguments {
    @Option(help: "검출 방식: model(Core ML 모델), full(Vision 전신), upper(Vision 상반신), pose(Vision 포즈)")
    var detector: DetectorKind = .model

    @Option(help: "model 방식에서 쓸 Core ML 모델 경로(.mlpackage, .mlmodel, .mlmodelc)", completion: .file())
    var model: String = "Models/yolo11m.mlpackage"

    @Option(help: "model 방식에서 이 값보다 신뢰도가 낮은 검출은 버린다.")
    var detectionConfidence: Double = 0.3

    @Option(help: "model 방식에서 모델을 돌릴 장치: all, cpu, gpu(CPU와 GPU), ne(CPU와 Neural Engine)")
    var computeUnits: String = "all"

    func make() async throws -> AnyPersonDetector {
        let units: MLComputeUnits
        switch computeUnits {
        case "cpu": units = .cpuOnly
        case "gpu": units = .cpuAndGPU
        case "ne": units = .cpuAndNeuralEngine
        default: units = .all
        }
        switch detector {
        case .full: return AnyPersonDetector(VisionPersonDetector(upperBodyOnly: false))
        case .upper: return AnyPersonDetector(VisionPersonDetector(upperBodyOnly: true))
        case .pose: return AnyPersonDetector(VisionPosePersonDetector())
        case .model: return AnyPersonDetector(try await CoreMLPersonDetector(modelURL: URL(fileURLWithPath: model), minimumConfidence: detectionConfidence, computeUnits: units))
        }
    }
}
