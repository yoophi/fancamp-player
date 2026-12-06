import ArgumentParser
import FanCamMedia
import Foundation

struct DetectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "detect", abstract: "지정한 시점의 프레임에서 인물을 검출한다.")

    @Argument(help: "영상 파일 경로", completion: .file())
    var video: String

    @Option(help: "검출할 시점(초)")
    var at: Double = 0

    @Option(help: "박스를 그린 프레임을 저장할 PNG 경로", completion: .file())
    var png: String?

    @OptionGroup var detectorOptions: DetectorOptions

    func run() async throws {
        let provider = AssetReaderFrameProvider(url: URL(fileURLWithPath: video))
        guard let frame = try await provider.frame(atOrAfter: at) else {
            throw ValidationError("\(at)초 이후에 프레임이 없다")
        }
        let clock = ContinuousClock()
        let started = clock.now
        let detections = try await detectorOptions.make().detect(in: frame)
        let elapsed = clock.now - started

        print("프레임 PTS \(String(format: "%.3f", frame.timestamp.seconds))초, 인물 \(detections.count)명, 검출 \(elapsed)")
        for (index, detection) in detections.enumerated() {
            let box = detection.boundingBox
            print(String(format: "  #%d  x=%.0f y=%.0f w=%.0f h=%.0f  신뢰도 %.2f", index, box.x, box.y, box.width, box.height, detection.confidence))
        }
        if let png {
            let boxes = detections.enumerated().map { FrameSnapshot.Box(rect: $1.boundingBox, label: "#\($0)") }
            try FrameSnapshot.write(frame: frame, boxes: boxes, to: URL(fileURLWithPath: png))
            print("저장: \(png)")
        }
    }
}
