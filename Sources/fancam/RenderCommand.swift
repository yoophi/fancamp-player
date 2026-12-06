import ArgumentParser
import FanCamCore
import FanCamMedia
import Foundation

/// 앱이 저장한 편집 문서(.fancam)를 화면 없이 내보낸다.
///
/// 앱과 같은 순서로 처리한다. 자동 추적 결과에 수동 박스를 채우고, 문서의 설정으로 크롭 경로를 만들고, 내보낸다.
/// 추적은 다시 하지 않는다.
struct RenderCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "render", abstract: "편집 문서(.fancam)를 영상으로 내보낸다.")

    @Argument(help: "편집 문서 경로(.fancam)", completion: .file())
    var document: String

    @Option(help: "출력 영상 경로(.mp4 또는 .mov)", completion: .file())
    var out: String?

    @Option(help: "출력의 짧은 변(픽셀). 생략하면 문서의 값, 없으면 1080")
    var shortSide: Int?

    @Option(help: "출력 프레임레이트의 상한. 생략하면 문서의 값")
    var maxFps: Double?

    @Flag(help: "추적된 구간만 잘라 이어 붙여 내보낸다(문서의 설정과 무관하게 켠다).")
    var trackedOnly = false

    @Flag(help: "출력 경로에 파일이 있으면 덮어쓴다.")
    var overwrite = false

    @Option(help: "크롭 경로를 이 간격(초)으로 표로 출력한다. 미리보기와 내보내기가 같은 표를 쓴다.")
    var printCrop: Double?

    func run() async throws {
        let documentURL = URL(fileURLWithPath: document)
        let project = try FanCamProject.load(from: documentURL)
        guard let video = project.resolveVideo(documentURL: documentURL) else {
            throw ValidationError("문서의 영상을 찾지 못했다: \(project.videoPath)")
        }
        guard project.matches(try FileAnalysisCache.fingerprint(of: video)) else {
            throw ValidationError("\(video.lastPathComponent)은 이 문서를 만든 영상과 다른 파일이다")
        }
        let settings = project.settings
        let manual = project.analysis.manualBoxes ?? []
        let base = project.analysis.trajectory ?? manual.first.map {
            TrackingTrajectory(target: TrackingTarget(trackID: 0, selectedAt: $0.timestamp, initialBox: $0.box))
        }
        guard let base else { throw ValidationError("문서에 추적 결과도 수동 박스도 없다") }
        let trajectory = base.filling(with: manual, interval: settings.trackingInterval > 0 ? settings.trackingInterval : 0.1)
        let cropPath = DefaultCropPathGenerator(keyTimestamps: Set(manual.map(\.timestamp))).makeCropPath(
            from: trajectory, sourceSize: project.analysis.sourceSize, configuration: settings.reframing)
        let spans = trajectory.trackedSpans(maximumGap: 0.75)
        print(String(
            format: "영상 %@, 지정 %d곳, 수동 박스 %d개, 관측 %d개, 추적된 구간 %d개(%.2f초), 끊긴 구간 %d개",
            video.lastPathComponent, project.analysis.seeds.count, manual.count, trajectory.observations.count,
            spans.count, spans.reduce(0) { $0 + $1.duration }, trajectory.failures.count))

        if let printCrop, let first = cropPath.keyframes.first?.timestamp.seconds, let last = cropPath.keyframes.last?.timestamp.seconds {
            for second in stride(from: first, through: last, by: max(0.01, printCrop)) {
                guard let region = cropPath.region(at: VideoTimestamp(seconds: second, timescale: 60000)) else { continue }
                print(String(format: "crop %.3f %.1f %.1f %.1f %.1f", second, region.x, region.y, region.width, region.height))
            }
        }
        guard let out else { return }

        let aspect = settings.reframing.aspectRatio
        let side = Double(shortSide ?? settings.exportShortSide ?? 1080)
        let outputSize = aspect.outputSize(
            longSide: Int((side * Double(max(aspect.width, aspect.height)) / Double(min(aspect.width, aspect.height))).rounded()))
        let frameLimit = maxFps ?? settings.exportMaximumFrameRate
        let metadata = try await AssetReaderFrameProvider(url: video).metadata()
        let bitRate = settings.exportQuality.flatMap(ExportConfiguration.Quality.init(rawValue:)).map {
            ExportConfiguration.bitRate(
                quality: $0, codec: settings.codec, outputSize: outputSize, frameRate: min(frameLimit ?? .infinity, metadata.nominalFrameRate))
        }
        let destination = URL(fileURLWithPath: out)
        let configuration = ExportConfiguration(
            container: destination.pathExtension.lowercased() == "mov" ? .mov : .mp4, codec: settings.codec, outputSize: outputSize,
            bitRate: bitRate, overwrite: overwrite, maximumFrameRate: frameLimit,
            ranges: trackedOnly || settings.exportsTrackedOnly == true ? spans.filter { $0.duration > 0 } : nil)
        let clock = ContinuousClock()
        let started = clock.now
        for try await event in AssetWriterExporter().export(source: video, cropPath: cropPath, to: destination, configuration: configuration) {
            if case .finished(let url) = event {
                let elapsed = clock.now - started
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                print(String(
                    format: "내보내기 %.1f초, 출력 %.0fx%.0f, 최대 메모리 %d MB", seconds, outputSize.width, outputSize.height,
                    ProcessMemory.peakResidentBytes / 1_048_576))
                print("저장: \(url.path)")
            }
        }
    }
}
