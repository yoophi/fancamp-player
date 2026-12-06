import ArgumentParser
import FanCamCore
import FanCamMedia
import Foundation

/// 같은 추적 경로에 여러 안정화 설정을 적용해 화면의 움직임을 수치로 비교한다.
struct CropStatsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "cropstats", abstract: "추적 경로에서 만든 크롭 경로의 움직임을 설정별로 비교한다.")

    @Argument(help: "track, seed, multi 명령이 쓴 JSON 경로", completion: .file())
    var track: String

    @Option(help: "추적 경로의 번호")
    var trackID: Int = 0

    @Option(help: "안정화의 시간 상수(초)")
    var smoothing: Double = 0.5

    func run() throws {
        let analysis = try Analysis.read(from: URL(fileURLWithPath: track))
        guard let trajectory = analysis.trajectories.first(where: { $0.target.trackID == trackID }) else {
            throw ValidationError("번호 \(trackID)인 추적 경로가 없다")
        }
        var variants: [(String, ReframingConfiguration)] = []
        var base = ReframingConfiguration(smoothingTimeConstant: smoothing, personMargin: 0.1)
        base.usesLookAhead = false
        variants.append(("EMA(지난 위치만)", base))
        base.usesLookAhead = true
        variants.append(("Look-ahead", base))
        var raw = base
        raw.smoothingTimeConstant = 0
        variants.append(("안정화 없음", raw))
        var limited = base
        limited.maximumZoomSpeed = 0.3
        variants.append(("Look-ahead + 확대 제한 0.3", limited))
        var dead = base
        dead.deadZone = 0.1
        variants.append(("Look-ahead + Dead Zone 10%", dead))

        print("설정 | 이동 거리(px) | 평균 속도 변화(px/s²) | 대상과의 평균 거리(px) | 최대 거리(px) | 최대 확대 변화(1초당 배)")
        for (name, configuration) in variants {
            let path = DefaultCropPathGenerator().makeCropPath(from: trajectory, sourceSize: analysis.sourceSize, configuration: configuration)
            // 추적된 구간 안에서만 0.1초 간격으로 잰다. 끊긴 구간은 화면이 멈춰 있어 비교에 넣지 않는다.
            var travel = 0.0, acceleration = 0.0, accelerationCount = 0, error = 0.0, worst = 0.0, count = 0, zoom = 1.0
            for span in trajectory.trackedSpans(maximumGap: 0.75) where span.duration >= 0.3 {
                var previous: PixelRect?
                var previousVelocity: Double?
                for second in stride(from: span.start.seconds, through: span.end.seconds, by: 0.1) {
                    let time = VideoTimestamp(seconds: second, timescale: 60000)
                    guard let region = path.region(at: time) else { continue }
                    if let box = trajectory.observations.min(by: { abs($0.timestamp.seconds - second) < abs($1.timestamp.seconds - second) })?.boundingBox {
                        let distance = ((region.midX - box.midX) * (region.midX - box.midX) + (region.midY - box.midY) * (region.midY - box.midY)).squareRoot()
                        error += distance
                        worst = max(worst, distance)
                        count += 1
                    }
                    if let previous {
                        let step = ((region.midX - previous.midX) * (region.midX - previous.midX) + (region.midY - previous.midY) * (region.midY - previous.midY)).squareRoot()
                        travel += step
                        let velocity = step / 0.1
                        if let previousVelocity {
                            acceleration += abs(velocity - previousVelocity) / 0.1
                            accelerationCount += 1
                        }
                        previousVelocity = velocity
                        let ratio = max(region.height / previous.height, previous.height / region.height)
                        zoom = max(zoom, pow(ratio, 10))
                    }
                    previous = region
                }
            }
            print(String(
                format: "%@ | %.0f | %.0f | %.1f | %.0f | %.2f", name, travel, acceleration / Double(max(accelerationCount, 1)),
                error / Double(max(count, 1)), worst, zoom))
        }
    }
}
