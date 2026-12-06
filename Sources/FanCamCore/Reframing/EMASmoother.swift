import Foundation

/// Exponential Moving Average로 점의 흔들림을 줄인다.
///
/// 계수를 프레임 수가 아니라 경과 시간으로 계산한다. 그래서 프레임 간격이 일정하지 않아도
/// (가변 프레임레이트, 건너뛴 프레임) 같은 시간 상수가 같은 반응 속도를 낸다.
public struct EMASmoother: TrajectorySmoother {
    public init() {}

    public func smooth(_ points: [TimedPoint], configuration: ReframingConfiguration) -> [TimedPoint] {
        let tau = configuration.smoothingTimeConstant
        guard tau > 0, var previous = points.first else { return points }

        var result = [previous]
        result.reserveCapacity(points.count)
        for current in points.dropFirst() {
            let dt = max(0, current.timestamp.seconds(since: previous.timestamp))
            let alpha = 1 - exp(-dt / tau)
            let smoothed = TimedPoint(
                timestamp: current.timestamp,
                point: PixelPoint(
                    x: previous.point.x + alpha * (current.point.x - previous.point.x),
                    y: previous.point.y + alpha * (current.point.y - previous.point.y)
                )
            )
            result.append(smoothed)
            previous = smoothed
        }
        return result
    }
}
