import ArgumentParser
import FanCamCore
import FanCamMedia
import Foundation

/// 외형 특징이 사람을 구분하는지 확인하는 진단 명령.
struct AppearanceCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appearance",
        abstract: "두 시점에 검출된 인물끼리의 외형 유사도를 표로 출력한다. 두 시점에서 인물의 좌우 순서가 같으면 대각선이 같은 사람이다.")

    @Argument(help: "영상 파일 경로", completion: .file())
    var video: String

    @Option(help: "첫 시점(초)")
    var a: Double

    @Option(help: "둘째 시점(초)")
    var b: Double

    @OptionGroup var detectorOptions: DetectorOptions

    func run() async throws {
        let provider = AssetReaderFrameProvider(url: URL(fileURLWithPath: video))
        let detector = try await detectorOptions.make()
        guard let frameA = try await provider.frame(atOrAfter: a), let frameB = try await provider.frame(atOrAfter: b) else {
            throw ValidationError("프레임이 없다")
        }
        let peopleA = try await detector.detect(in: frameA).map(\.boundingBox)
        let peopleB = try await detector.detect(in: frameB).map(\.boundingBox)
        print("\(a)초 \(peopleA.count)명, \(b)초 \(peopleB.count)명 (행: \(a)초, 열: \(b)초)")

        for bins in [8, 16, 32] {
            let histogram = ColorHistogramReIdentifier(chromaBins: bins)
            try await table("색 히스토그램 (Cb, Cr 각 \(bins)칸)", peopleA, frameA, peopleB, frameB, histogram)
        }
        for bands in [3, 4] {
            try await table("색 히스토그램 (32칸, 위아래 \(bands)띠)", peopleA, frameA, peopleB, frameB, ColorHistogramReIdentifier(chromaBins: 32, bands: bands))
        }
        try await table("색 히스토그램 (32칸, 3띠, 조명 보정)", peopleA, frameA, peopleB, frameB, ColorHistogramReIdentifier(chromaBins: 32, bands: 3, normalizesIllumination: true))
        try await table("Vision feature print", peopleA, frameA, peopleB, frameB, FeaturePrintReIdentifier())
    }

    private func table<R: PersonReIdentifier>(
        _ title: String, _ boxesA: [PixelRect], _ frameA: PixelBufferFrame, _ boxesB: [PixelRect], _ frameB: PixelBufferFrame, _ reidentifier: R
    ) async throws where R.Frame == PixelBufferFrame {
        var descriptorsA: [R.Descriptor] = []
        var descriptorsB: [R.Descriptor] = []
        for box in boxesA { descriptorsA.append(try await reidentifier.describe(box, in: frameA)) }
        for box in boxesB { descriptorsB.append(try await reidentifier.describe(box, in: frameB)) }
        print("\n\(title)")
        var correct = 0
        var margins: [Double] = []
        for (row, a) in descriptorsA.enumerated() {
            let similarities = descriptorsB.map { reidentifier.similarity(a, $0) }
            print("  #\(row)  " + similarities.map { String(format: "%.3f", $0) }.joined(separator: "  "))
            guard row < similarities.count, let best = similarities.indices.max(by: { similarities[$0] < similarities[$1] }) else { continue }
            if best == row { correct += 1 }
            let others = similarities.enumerated().filter { $0.offset != row }.map(\.element).max() ?? 0
            margins.append(similarities[row] - others)
        }
        print("  대각선이 가장 큰 행 \(correct)/\(min(descriptorsA.count, descriptorsB.count)), 같은 사람과 가장 비슷한 남의 차이: "
              + margins.map { String(format: "%+.3f", $0) }.joined(separator: " "))
    }
}
