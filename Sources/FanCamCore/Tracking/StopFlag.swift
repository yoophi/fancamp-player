import Synchronization

/// 진행 중인 추적을 멈추라는 신호. 멈추면 그때까지의 결과를 버리지 않고 돌려준다.
public final class StopFlag: Sendable {
    private let stopped = Mutex(false)

    public init() {}

    public func stop() { stopped.withLock { $0 = true } }
    public var isStopped: Bool { stopped.withLock { $0 } }
}

/// 한 번의 추적이 낸 결과와 실제로 처리한 구간. 중간에 멈췄으면 `covered`가 요청한 구간보다 짧다.
public struct TrackingSegment: Sendable {
    public var trajectory: TrackingTrajectory
    public var covered: TimeSpan

    public init(trajectory: TrackingTrajectory, covered: TimeSpan) {
        self.trajectory = trajectory
        self.covered = covered
    }
}

/// 추적이 프레임마다 알리는 진행 상황. 진행률(0에서 1 사이), 그 프레임의 시각, 추적한 박스(놓쳤으면 nil)다.
public typealias TrackingProgress = @Sendable (Double, VideoTimestamp, PixelRect?) -> Void
