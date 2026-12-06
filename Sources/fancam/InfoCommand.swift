import ArgumentParser
import FanCamMedia
import Foundation

struct InfoCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "info", abstract: "영상의 메타데이터와 프레임 수를 출력한다.")

    @Argument(help: "영상 파일 경로", completion: .file())
    var video: String

    @Flag(help: "프레임을 세지 않고 메타데이터만 출력한다.")
    var skipFrames = false

    func run() async throws {
        let provider = AssetReaderFrameProvider(url: URL(fileURLWithPath: video))
        let metadata = try await provider.metadata()
        print("저장 크기      \(Int(metadata.storedSize.width))x\(Int(metadata.storedSize.height))")
        print("표시 크기      \(Int(metadata.displaySize.width))x\(Int(metadata.displaySize.height))")
        print("회전           \(metadata.rotation.rawValue)도")
        print("길이           \(String(format: "%.3f", metadata.duration.seconds))초")
        print("프레임레이트   \(String(format: "%.3f", metadata.nominalFrameRate)) fps\(metadata.isVariableFrameRate ? " (가변으로 추정)" : "")")
        print("영상 코덱      \(metadata.videoCodec)")
        print("오디오 트랙    \(metadata.audioTrackCount)개 \(metadata.audioCodecs.joined(separator: ", "))")
        print("색 속성        \(metadata.colorPrimaries ?? "-") / \(metadata.transferFunction ?? "-") / \(metadata.yCbCrMatrix ?? "-")")
        guard !skipFrames else { return }

        let clock = ContinuousClock()
        let started = clock.now
        var count = 0
        var first: VideoTimestamp?
        var last: VideoTimestamp?
        var memoryAtQuarter = 0
        for try await frame in provider.frames() {
            if first == nil { first = frame.timestamp }
            last = frame.timestamp
            count += 1
            if count == 300 { memoryAtQuarter = ProcessMemory.peakResidentBytes }
        }
        let elapsed = Double((clock.now - started).components.seconds) + Double((clock.now - started).components.attoseconds) / 1e18
        print("프레임 수      \(count)")
        if let first, let last {
            print("PTS 범위       \(String(format: "%.3f", first.seconds)) ~ \(String(format: "%.3f", last.seconds))초")
        }
        print("디코딩 속도    \(String(format: "%.1f", Double(count) / max(elapsed, 0.001))) fps (\(String(format: "%.1f", elapsed))초)")
        print("최대 메모리    300프레임 시점 \(memoryAtQuarter / 1_048_576) MB, 끝 \(ProcessMemory.peakResidentBytes / 1_048_576) MB")
    }
}
