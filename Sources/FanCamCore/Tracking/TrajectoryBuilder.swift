import Foundation

/// 프레임마다의 추적 결과를 모아 추적 경로를 만든다.
///
/// 연속으로 실패한 프레임을 하나의 실패 구간으로 묶는다. 구간은 처음 실패한 프레임의 시각부터
/// 다시 성공한 프레임의 시각까지다.
public struct TrajectoryBuilder: Sendable {
    public private(set) var trajectory: TrackingTrajectory
    private var openFailure: (start: VideoTimestamp, reason: TrackingFailure.Reason)?
    private var lastTimestamp: VideoTimestamp?

    public init(target: TrackingTarget) {
        trajectory = TrackingTrajectory(target: target)
    }

    public mutating func append(_ step: TrackingStep, at timestamp: VideoTimestamp) {
        lastTimestamp = timestamp
        switch step {
        case .tracked(let observation):
            if let open = openFailure {
                trajectory.failures.append(TrackingFailure(span: TimeSpan(start: open.start, end: timestamp), reason: open.reason))
                openFailure = nil
            }
            trajectory.observations.append(observation)
        case .failed(let reason):
            // 구간의 사유는 처음 실패한 사유를 유지한다.
            if openFailure == nil { openFailure = (timestamp, reason) }
        }
    }

    /// 열려 있는 실패 구간을 닫고 경로를 돌려준다.
    /// - Parameter end: 영상의 끝 시각. 마지막 프레임까지 실패했으면 여기까지를 실패 구간으로 본다.
    public mutating func finish(end: VideoTimestamp? = nil) -> TrackingTrajectory {
        if let open = openFailure, let last = lastTimestamp {
            let end = max(end ?? last, last)
            trajectory.failures.append(TrackingFailure(span: TimeSpan(start: open.start, end: end), reason: open.reason))
            openFailure = nil
        }
        return trajectory
    }
}
