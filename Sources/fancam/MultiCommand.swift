import ArgumentParser
import FanCamCore
import FanCamMedia
import Foundation

/// 한 프레임에 보이는 사람을 모두 함께 추적하고, 원하면 사람마다 영상을 내보낸다.
struct MultiCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "multi", abstract: "한 프레임의 인물을 모두 함께 추적한다. 분석 한 번으로 인물별 경로와 영상을 만든다.")

    @Argument(help: "영상 파일 경로", completion: .file())
    var video: String

    @Option(help: "인물을 고를 시점(초). 이 프레임에서 검출된 사람을 모두 추적한다.")
    var at: Double

    @Option(help: "추적할 길이(초). 생략하면 영상 끝까지")
    var length: Double?

    @Option(help: "추적할 프레임 사이의 간격(초)")
    var interval: Double = 0.1

    @Option(help: "추적 경로를 쓸 JSON 경로. 인물마다 경로 하나가 들어간다.")
    var out: String?

    @Option(help: "인물별 영상을 쓸 폴더. person-<번호>.mp4로 저장한다.")
    var exportDir: String?

    @Option(help: "내보낼 영상의 짧은 변(픽셀)")
    var shortSide: Int = 720

    @Flag(help: "인물별 영상에 추적된 구간만 넣는다.")
    var trackedOnly = false

    @OptionGroup var detectorOptions: DetectorOptions

    func run() async throws {
        let url = URL(fileURLWithPath: video)
        let provider = AssetReaderFrameProvider(url: url)
        let metadata = try await provider.metadata()
        let detector = try await detectorOptions.make()
        guard let frame = try await provider.frame(atOrAfter: at) else { throw ValidationError("프레임이 없다") }
        let people = try await detector.detect(in: frame).sorted { $0.boundingBox.midX < $1.boundingBox.midX }
        guard !people.isEmpty else { throw ValidationError("검출된 인물이 없다") }
        let end = length.map { min(metadata.duration, VideoTimestamp(seconds: frame.timestamp.seconds + $0)) } ?? metadata.duration
        let span = TimeSpan(start: frame.timestamp, end: end)
        let tracking = MultiPersonTracking(detector: detector, sampleInterval: interval)

        let clock = ContinuousClock()
        let started = clock.now
        let trajectories = try await tracking.track(seeds: people.map(\.boundingBox), in: span, video: url)
        let elapsed = clock.now - started
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        print(String(
            format: "%d명을 %.2f~%.2f초에서 추적, 걸린 시간 %.1f초 (영상 길이의 %.2f배 속도), 최대 메모리 %d MB",
            people.count, span.start.seconds, span.end.seconds, seconds, span.duration / max(seconds, 0.001),
            ProcessMemory.peakResidentBytes / 1_048_576))
        for trajectory in trajectories {
            let spans = trajectory.trackedSpans(maximumGap: 0.75)
            print(String(
                format: "  #%d  시작 x=%.0f  추적 %.1f초 (%.0f%%)  구간 %d개  실패 구간 %d개",
                trajectory.target.trackID, trajectory.target.initialBox.midX, spans.reduce(0) { $0 + $1.duration },
                100 * spans.reduce(0) { $0 + $1.duration } / max(span.duration, 0.001), spans.count, trajectory.failures.count))
        }

        if let out {
            let analysis = AnalysisResult(
                sourceSize: metadata.displaySize, engine: tracking.engine, settings: AnalysisSettings(detectionInterval: 0),
                trajectories: trajectories)
            try Analysis.write(analysis, to: URL(fileURLWithPath: out))
            print("저장: \(out)")
        }

        guard let exportDir else { return }
        let folder = URL(fileURLWithPath: exportDir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let reframing = ReframingConfiguration(personMargin: 0.1)
        let outputSize = AspectRatio.portrait9x16.outputSize(longSide: Int((Double(shortSide) * 16 / 9).rounded()))
        let exportStarted = clock.now
        for trajectory in trajectories where !trajectory.observations.isEmpty {
            let cropPath = DefaultCropPathGenerator().makeCropPath(from: trajectory, sourceSize: metadata.displaySize, configuration: reframing)
            let ranges = trackedOnly ? trajectory.trackedSpans(maximumGap: 0.75).filter { $0.duration > 0 } : [span]
            guard !ranges.isEmpty else { continue }
            let destination = folder.appendingPathComponent("person-\(trajectory.target.trackID).mp4")
            let configuration = ExportConfiguration(outputSize: outputSize, overwrite: true, ranges: ranges)
            for try await _ in AssetWriterExporter().export(source: url, cropPath: cropPath, to: destination, configuration: configuration) {}
            print("  내보냄: \(destination.path)")
        }
        let exportElapsed = clock.now - exportStarted
        print(String(format: "인물별 내보내기 %.1f초", Double(exportElapsed.components.seconds) + Double(exportElapsed.components.attoseconds) / 1e18))
    }
}
