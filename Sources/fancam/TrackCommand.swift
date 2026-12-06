import ArgumentParser
import FanCamCore
import FanCamMedia
import Foundation

/// 추적 대상을 고르는 옵션. `track`과 `run`이 함께 쓴다.
struct TargetOptions: ParsableArguments {
    @Option(help: "대상을 고를 시점(초)")
    var at: Double = 0

    @Option(help: "그 시점에 검출된 인물 번호(왼쪽부터 0)")
    var person: Int?

    @Option(help: "대상 박스를 직접 지정한다: x,y,w,h (표시 방향의 픽셀, 원점 왼쪽 위)")
    var box: String?

    @OptionGroup var detectorOptions: DetectorOptions

    @Option(help: "추적 방식: vision(Vision 객체 추적), association(매 프레임 검출 + 위치와 옷 색 연관)")
    var tracker: TrackerKind = .association

    @Option(help: "vision 방식에서 몇 프레임마다 검출 결과와 대조할지")
    var detectionInterval: Int = 5

    @Option(help: "association 방식에서 대상으로 인정할 최소 외형 유사도")
    var minSimilarity: Double = TargetAssociator.Configuration().minimumSimilarity

    @Option(help: "association 방식에서 잃은 대상을 다시 잡을 때 필요한 최소 외형 유사도")
    var reacquireSimilarity: Double = TargetAssociator.Configuration().reacquireSimilarity

    @Option(help: "추적 신뢰도가 이 값보다 낮으면 실패로 본다.")
    var minConfidence: Double = 0.3

    func resolveTarget(provider: AssetReaderFrameProvider) async throws -> (TrackingTarget, VideoTimestamp) {
        guard let frame = try await provider.frame(atOrAfter: at) else {
            throw ValidationError("\(at)초 이후에 프레임이 없다")
        }
        let initialBox: PixelRect
        if let box {
            let parts = box.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 4 else { throw ValidationError("--box는 x,y,w,h 형식이다") }
            initialBox = PixelRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
        } else if let person {
            let detections = try await detectorOptions.make().detect(in: frame)
            guard detections.indices.contains(person) else {
                throw ValidationError("\(at)초에 검출된 인물은 \(detections.count)명이다. --person \(person)은 없다")
            }
            initialBox = detections[person].boundingBox
        } else {
            throw ValidationError("--person 또는 --box로 대상을 지정한다")
        }
        return (TrackingTarget(trackID: 0, selectedAt: frame.timestamp, initialBox: initialBox), frame.timestamp)
    }

    var settings: AnalysisSettings {
        // association 방식은 추적기가 매 프레임 검출하므로 분석기의 검출 대조를 끈다.
        AnalysisSettings(
            detectionInterval: tracker == .vision ? detectionInterval : 0,
            minimumTrackingConfidence: tracker == .vision ? minConfidence : 0)
    }

    var associatorConfiguration: TargetAssociator.Configuration {
        var configuration = TargetAssociator.Configuration()
        configuration.minimumSimilarity = minSimilarity
        configuration.reacquireSimilarity = reacquireSimilarity
        return configuration
    }
}

struct TrackCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "track", abstract: "고른 인물을 영상 끝까지 추적하고 추적 경로를 JSON으로 쓴다.")

    @Argument(help: "영상 파일 경로", completion: .file())
    var video: String

    @OptionGroup var target: TargetOptions

    @Option(help: "추적 경로를 쓸 JSON 경로", completion: .file())
    var out: String

    @Option(help: "박스를 그린 프레임을 저장할 폴더", completion: .directory)
    var snapshots: String?

    @Option(help: "스냅샷을 저장할 간격(초)")
    var snapshotEvery: Double = 10

    @Option(help: "여기까지만 추적한다(초). 생략하면 끝까지다.")
    var until: Double?

    func run() async throws {
        let result = try await Analysis.run(
            video: URL(fileURLWithPath: video), target: target, until: until,
            snapshots: snapshots.map { URL(fileURLWithPath: $0) }, snapshotEvery: snapshotEvery)
        try Analysis.write(result.analysis, to: URL(fileURLWithPath: out))
        print("저장: \(out)")
    }
}

/// 분석 실행과 요약 출력. `track`과 `run`이 함께 쓴다.
enum Analysis {
    struct Result {
        var analysis: AnalysisResult
        var metrics: AnalysisMetrics
        var metadata: VideoMetadata
    }

    static func run(video: URL, target options: TargetOptions, until: Double?, snapshots: URL?, snapshotEvery: Double) async throws -> Result {
        let provider = AssetReaderFrameProvider(url: video)
        let metadata = try await provider.metadata()
        let (target, startTime) = try await options.resolveTarget(provider: provider)
        let endTime = until.map { VideoTimestamp(seconds: $0) } ?? metadata.duration
        let box = target.initialBox
        print(String(format: "대상: %.3f초, x=%.0f y=%.0f w=%.0f h=%.0f", startTime.seconds, box.x, box.y, box.width, box.height))

        if let snapshots {
            try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        }
        let detector = try await options.detectorOptions.make()
        let association = AppearanceAssociationTracker(detector: detector, configuration: options.associatorConfiguration)
        let tracker: AnyPersonTracker = switch options.tracker {
        case .vision: AnyPersonTracker(VisionObjectTracker())
        case .association: AnyPersonTracker(association)
        }
        let analyzer = TrackingAnalyzer(detector: detector, tracker: tracker, settings: options.settings)
        let span = TimeSpan(start: startTime, end: endTime)
        let frames = provider.frames(in: span).filter { $0.timestamp >= startTime }

        var nextSnapshot = startTime.seconds
        var lastBox = box
        let output = try await analyzer.analyze(target: target, frames: frames, end: endTime) { frame, step, detections in
            if case .tracked(let observation) = step { lastBox = observation.boundingBox }
            guard let snapshots, frame.timestamp.seconds >= nextSnapshot else { return }
            nextSnapshot += snapshotEvery
            let shown = options.tracker == .association ? await association.lastDetections : (detections ?? [])
            var boxes = shown.map { FrameSnapshot.Box(rect: $0.boundingBox) }
            let label: String = switch step {
            case .tracked(let observation): String(format: "%.2f", observation.confidence)
            case .failed(let reason): "FAILED \(reason.rawValue)"
            }
            boxes.append(FrameSnapshot.Box(rect: lastBox, label: label, style: .target))
            let name = String(format: "track-%06.1f.png", frame.timestamp.seconds)
            try FrameSnapshot.write(frame: frame, boxes: boxes, to: snapshots.appendingPathComponent(name))
        }

        let trajectory = output.trajectory
        let metrics = output.metrics
        let tracked = max(0.001, endTime.seconds(since: startTime))
        print("프레임 \(metrics.frameCount)개, 분석 \(String(format: "%.1f", metrics.totalSeconds))초 (\(String(format: "%.1f", metrics.framesPerSecond)) fps)")
        print("추적 시간    \(metrics.tracking.summary)")
        print("검출 시간    \(metrics.detection.summary)")
        print("검출 대조    확인 \(metrics.confirmedChecks), 불일치 \(metrics.unconfirmedChecks), 검출 없음 \(metrics.emptyChecks)")
        print("관측 \(trajectory.observations.count)개, 실패 구간 \(trajectory.failures.count)개, 실패 비율 \(String(format: "%.1f", 100 * trajectory.failureDuration / tracked))%")
        for failure in trajectory.failures.prefix(20) {
            print(String(format: "  실패 %.2f ~ %.2f초 (%@)", failure.span.start.seconds, failure.span.end.seconds, failure.reason.rawValue))
        }
        if trajectory.failures.count > 20 { print("  ... 외 \(trajectory.failures.count - 20)개") }
        print("최대 메모리  \(ProcessMemory.peakResidentBytes / 1_048_576) MB")

        let analysis = AnalysisResult(
            sourceSize: metadata.displaySize,
            engine: EngineVersion(detector: detector.version, tracker: tracker.version, schema: 1),
            settings: options.settings, trajectories: [trajectory])
        return Result(analysis: analysis, metrics: metrics, metadata: metadata)
    }

    static func write(_ analysis: AnalysisResult, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(analysis).write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> AnalysisResult {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AnalysisResult.self, from: Data(contentsOf: url))
    }
}

enum TrackerKind: String, ExpressibleByArgument, CaseIterable {
    case vision, association
}
