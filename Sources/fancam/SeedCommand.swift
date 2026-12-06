import ArgumentParser
import FanCamCore
import FanCamMedia
import Foundation

/// 앱이 쓰는 추적 방식(지정 지점에서 미래 쪽, 이어서 과거 쪽)을 화면 없이 돌려 본다.
struct SeedCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "seed", abstract: "지정한 프레임에서 미래 쪽을 먼저, 이어서 과거 쪽을 추적하고 요약을 출력한다.")

    @Argument(help: "영상 파일 경로", completion: .file())
    var video: String

    @Option(help: "대상을 지정할 시점(초)")
    var at: Double

    @Option(help: "그 시점에 검출된 인물 번호(왼쪽부터 0)")
    var person: Int

    @Option(help: "미래 쪽으로 추적할 길이(초)")
    var forward: Double = 10

    @Option(help: "과거 쪽으로 거슬러 갈 최대 길이(초)")
    var backward: Double = 10

    @Option(help: "추적할 프레임 사이의 간격(초). 0이면 모든 프레임")
    var interval: Double = 0.1

    @Option(help: "추적 경로를 쓸 JSON 경로")
    var out: String?

    @Option(help: "결과를 편집 문서(.fancam)로 쓸 경로. 앱에서 열거나 render 명령으로 내보낸다.")
    var document: String?

    @OptionGroup var detectorOptions: DetectorOptions

    func run() async throws {
        let url = URL(fileURLWithPath: video)
        let provider = AssetReaderFrameProvider(url: url)
        let metadata = try await provider.metadata()
        let detector = try await detectorOptions.make()
        guard let frame = try await provider.frame(atOrAfter: at) else { throw ValidationError("프레임이 없다") }
        let people = try await detector.detect(in: frame)
        guard people.indices.contains(person) else { throw ValidationError("검출된 인물은 \(people.count)명이다") }
        let seed = TrackingSeed(timestamp: frame.timestamp, box: people[person].boundingBox)
        let tracking = SeedTracking(detector: detector, sampleInterval: interval)
        let clock = ContinuousClock()

        let end = min(metadata.duration, VideoTimestamp(seconds: seed.timestamp.seconds + forward))
        var started = clock.now
        let ahead = try await tracking.trackForward(seed: seed, in: TimeSpan(start: seed.timestamp, end: end), video: url)
        report("미래 쪽", ahead, seconds: clock.now - started)

        started = clock.now
        let earliest = VideoTimestamp(seconds: max(0, seed.timestamp.seconds - backward))
        let behind = try await tracking.trackBackward(seed: seed, to: earliest, video: url)
        report("과거 쪽", behind, seconds: clock.now - started)

        let merged = TrackingTrajectory(target: ahead.trajectory.target)
            .replacing(ahead.covered, with: ahead.trajectory).replacing(behind.covered, with: behind.trajectory)
        if let document {
            let documentURL = URL(fileURLWithPath: document)
            let analysis = AnalysisDocument(
                fingerprint: try FileAnalysisCache.fingerprint(of: url), engine: tracking.engine, sourceSize: metadata.displaySize,
                seeds: [seed], trajectory: merged, manualBoxes: [])
            let settings = FanCamProject.Settings(
                reframing: ReframingConfiguration(personMargin: 0.1), preset: "shorts", trackingInterval: interval, codec: .h264,
                showsTrackingOverlay: true, playsTrackedOnly: true)
            try FanCamProject(video: url, documentURL: documentURL, analysis: analysis, settings: settings).save(to: documentURL)
            print("문서 저장: \(document)")
        }
        if let out {
            let analysis = AnalysisResult(
                sourceSize: metadata.displaySize, engine: tracking.engine,
                settings: AnalysisSettings(detectionInterval: 0), trajectories: [merged])
            try Analysis.write(analysis, to: URL(fileURLWithPath: out))
            print("저장: \(out)")
        }
    }

    private func report(_ title: String, _ output: SeedTracking.Output, seconds: Duration) {
        let observations = output.trajectory.observations
        let gaps = zip(observations, observations.dropFirst()).map { $1.timestamp.seconds(since: $0.timestamp) }
        let elapsed = Double(seconds.components.seconds) + Double(seconds.components.attoseconds) / 1e18
        print(String(
            format: "%@: %.2f~%.2f초 처리, 관측 %d개, 관측 간격 중앙값 %.3f초, 실패 구간 %d개(%.1f초), 걸린 시간 %.1f초 (영상 길이의 %.2f배 속도)",
            title, output.covered.start.seconds, output.covered.end.seconds, observations.count,
            gaps.sorted().dropFirst(gaps.count / 2).first ?? 0, output.trajectory.failures.count, output.trajectory.failureDuration,
            elapsed, output.covered.duration / max(elapsed, 0.001)))
    }
}
