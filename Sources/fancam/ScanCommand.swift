import ArgumentParser
import FanCamMedia
import Foundation

struct ScanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "scan", abstract: "영상 전체를 일정 간격으로 검출해 시점별 인원과 검출 시간을 집계한다.")

    @Argument(help: "영상 파일 경로", completion: .file())
    var video: String

    @Option(help: "몇 프레임마다 검출할지")
    var every: Int = 15

    @Option(help: "이 시각(초)까지만 본다. 생략하면 끝까지")
    var until: Double?

    @OptionGroup var detectorOptions: DetectorOptions

    func run() async throws {
        let provider = AssetReaderFrameProvider(url: URL(fileURLWithPath: video))
        let detector = try await detectorOptions.make()
        let clock = ContinuousClock()
        var index = 0
        var counts: [Int] = []
        var latencies: [Double] = []
        var line = ""
        for try await frame in provider.frames() {
            if let until, frame.timestamp.seconds > until { break }
            defer { index += 1 }
            guard index % every == 0 else { continue }
            let started = clock.now
            let detections = try await detector.detect(in: frame)
            let elapsed = clock.now - started
            latencies.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
            counts.append(detections.count)
            line += detections.count > 9 ? "+" : String(detections.count)
            if line.count == 60 {
                print(String(format: "%6.1f초  ", frame.timestamp.seconds) + line)
                line = ""
            }
        }
        if !line.isEmpty { print("  (끝)   " + line) }

        let sorted = latencies.dropFirst().sorted()   // 첫 호출은 모델 로딩이 섞이므로 뺀다.
        let histogram = Dictionary(grouping: counts, by: { $0 }).mapValues(\.count).sorted { $0.key < $1.key }
        print("검출한 프레임 \(counts.count)개 (전체 \(index)프레임, \(every)프레임 간격)")
        print("인원별 프레임 수: " + histogram.map { "\($0.key)명=\($0.value)" }.joined(separator: " "))
        print("0명인 프레임 비율 \(String(format: "%.1f", 100 * Double(counts.filter { $0 == 0 }.count) / Double(max(counts.count, 1))))%")
        if !sorted.isEmpty {
            print(String(format: "검출 시간 평균 %.1f ms, 중앙값 %.1f ms, 95번째 백분위 %.1f ms (첫 호출 %.0f ms 제외)",
                         sorted.reduce(0, +) / Double(sorted.count), sorted[sorted.count / 2], sorted[Int(Double(sorted.count) * 0.95)], latencies[0]))
        }
    }
}
