import FanCamCore

/// 추적 방식을 실행 시점에 고를 수 있게 감싼다.
public struct AnyPersonTracker: PersonTracker {
    public let version: String
    private let startBody: @Sendable (TrackingTarget, PixelBufferFrame) async throws -> Void
    private let trackBody: @Sendable (PixelBufferFrame) async throws -> TrackingStep
    private let finishBody: @Sendable () async -> Void

    public init<Tracker: PersonTracker>(_ tracker: Tracker) where Tracker.Frame == PixelBufferFrame {
        version = tracker.version
        startBody = { try await tracker.start(target: $0, in: $1) }
        trackBody = { try await tracker.track(in: $0) }
        finishBody = { await tracker.finish() }
    }

    public func start(target: TrackingTarget, in frame: PixelBufferFrame) async throws {
        try await startBody(target, frame)
    }

    public func track(in frame: PixelBufferFrame) async throws -> TrackingStep {
        try await trackBody(frame)
    }

    public func finish() async {
        await finishBody()
    }
}
