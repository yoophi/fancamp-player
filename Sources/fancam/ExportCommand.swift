import ArgumentParser
import FanCamCore
import FanCamMedia
import Foundation

/// 크롭과 인코딩 옵션. `export`와 `run`이 함께 쓴다.
struct ReframeOptions: ParsableArguments {
    @Option(help: "확대 수준. 1이면 원본 안에 들어가는 가장 큰 9:16 크롭이다.")
    var zoom: Double = 1

    @Option(help: "안정화의 시간 상수(초). 0이면 안정화하지 않는다.")
    var smoothing: Double = 0.5

    @Option(help: "박스 안에서 카메라가 향할 세로 위치(0이 위, 1이 아래)")
    var verticalAnchor: Double = 0.4

    @Option(help: "출력 영상의 긴 변 길이(픽셀)")
    var longSide: Int = 1920

    @Option(help: "영상 비트레이트(Mbps). 생략하면 인코더 기본값이다.")
    var bitrate: Double?

    @Flag(help: "출력 경로에 파일이 있으면 덮어쓴다.")
    var overwrite = false

    @Option(help: "출력 프레임레이트의 상한. 원본이 더 빠르면 프레임을 건너뛴다.")
    var maxFps: Double?

    @Flag(help: "추적된 구간만 잘라 이어 붙여 내보낸다.")
    var trackedOnly = false

    @Option(help: "Dead Zone. 크롭 크기에 대한 비율(0이면 쓰지 않는다).")
    var deadZone: Double = 0

    @Option(help: "카메라의 최대 이동 속도(초당 크롭 높이의 배수)")
    var maxPanSpeed: Double?

    @Option(help: "인물 여백. 주면 크롭 크기를 인물에 맞춘다(예: 0.1).")
    var personMargin: Double?

    @Option(help: "추적 경로가 여럿일 때 쓸 경로의 번호(Tracking ID)")
    var trackID: Int = 0

    var reframing: ReframingConfiguration {
        ReframingConfiguration(
            aspectRatio: .portrait9x16, zoom: zoom, smoothingTimeConstant: smoothing, verticalAnchor: verticalAnchor,
            personMargin: personMargin, deadZone: deadZone, maximumPanSpeed: maxPanSpeed)
    }

    func export(video: URL, analysis: AnalysisResult, to destination: URL) async throws {
        guard let trajectory = analysis.trajectories.first(where: { $0.target.trackID == trackID }) ?? (trackID == 0 ? analysis.trajectories.first : nil) else {
            throw ValidationError("번호 \(trackID)인 추적 경로가 없다")
        }
        let cropPath = DefaultCropPathGenerator().makeCropPath(
            from: trajectory, sourceSize: analysis.sourceSize, configuration: reframing)
        guard let firstRegion = cropPath.keyframes.first?.region else { throw ValidationError("크롭 경로가 비어 있다") }
        let outputSize = AspectRatio.portrait9x16.outputSize(longSide: longSide)
        print(String(format: "크롭 %.1fx%.1f → 출력 %.0fx%.0f (배율 %.2f)",
                     firstRegion.width, firstRegion.height, outputSize.width, outputSize.height, outputSize.width / firstRegion.width))

        let ranges = trackedOnly ? trajectory.trackedSpans(maximumGap: 0.75) : nil
        if let ranges { print(String(format: "추적된 구간 %d개, 모두 %.2f초", ranges.count, ranges.reduce(0) { $0 + $1.duration })) }
        let configuration = ExportConfiguration(
            outputSize: outputSize, bitRate: bitrate.map { Int($0 * 1_000_000) }, overwrite: overwrite,
            maximumFrameRate: maxFps, ranges: ranges)
        let clock = ContinuousClock()
        let started = clock.now
        var lastPrinted = -1
        for try await event in AssetWriterExporter().export(source: video, cropPath: cropPath, to: destination, configuration: configuration) {
            switch event {
            case .progress(let fraction):
                let percent = Int(fraction * 100) / 10 * 10
                if percent != lastPrinted {
                    lastPrinted = percent
                    print("  \(percent)%")
                }
            case .finished(let url):
                let elapsed = clock.now - started
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                print(String(format: "내보내기 %.1f초, 최대 메모리 %d MB", seconds, ProcessMemory.peakResidentBytes / 1_048_576))
                print("저장: \(url.path)")
            }
        }
    }
}

struct ExportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "export", abstract: "추적 경로로 9:16 영상을 만든다.")

    @Argument(help: "원본 영상 파일 경로", completion: .file())
    var video: String

    @Option(help: "track 명령이 쓴 JSON 경로", completion: .file())
    var track: String

    @Option(help: "출력 영상 경로", completion: .file())
    var out: String

    @OptionGroup var reframe: ReframeOptions

    func run() async throws {
        let analysis = try Analysis.read(from: URL(fileURLWithPath: track))
        try await reframe.export(video: URL(fileURLWithPath: video), analysis: analysis, to: URL(fileURLWithPath: out))
    }
}

struct RunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "run", abstract: "추적부터 9:16 영상 출력까지 한 번에 한다.")

    @Argument(help: "원본 영상 파일 경로", completion: .file())
    var video: String

    @OptionGroup var target: TargetOptions

    @Option(help: "출력 영상 경로", completion: .file())
    var out: String

    @Option(help: "추적 경로도 JSON으로 남길 경로", completion: .file())
    var trackOut: String?

    @OptionGroup var reframe: ReframeOptions

    func run() async throws {
        let url = URL(fileURLWithPath: video)
        let result = try await Analysis.run(video: url, target: target, until: nil, snapshots: nil, snapshotEvery: 10)
        if let trackOut {
            try Analysis.write(result.analysis, to: URL(fileURLWithPath: trackOut))
        }
        try await reframe.export(video: url, analysis: result.analysis, to: URL(fileURLWithPath: out))
    }
}
