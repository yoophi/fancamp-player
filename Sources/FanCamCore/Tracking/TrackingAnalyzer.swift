import Foundation

/// 검출, 추적, 실패 판정을 조립해 대상 한 명의 추적 경로를 만든다. 포트만 알고 구현을 모른다.
public struct TrackingAnalyzer<Detector: PersonDetector, Tracker: PersonTracker>: Sendable
where Detector.Frame == Tracker.Frame {
    public typealias Frame = Tracker.Frame

    public var detector: Detector
    public var tracker: Tracker
    public var settings: AnalysisSettings
    /// 검출 대조가 몇 번 이어서 어긋나면 벗어난 것으로 볼지.
    public var driftPatience: Int

    public init(detector: Detector, tracker: Tracker, settings: AnalysisSettings = AnalysisSettings(), driftPatience: Int = 3) {
        self.detector = detector
        self.tracker = tracker
        self.settings = settings
        self.driftPatience = driftPatience
    }

    public struct Output: Sendable {
        public var trajectory: TrackingTrajectory
        public var metrics: AnalysisMetrics
    }

    /// - Parameters:
    ///   - frames: 대상을 고른 프레임부터 시작하는 프레임들. 첫 프레임에 `target.initialBox`가 있다.
    ///   - end: 영상의 끝 시각. 마지막까지 실패했을 때 실패 구간의 끝으로 쓴다.
    ///   - onFrame: 프레임마다 결과와 함께 불린다. 진행률 표시와 스냅샷 저장에 쓴다.
    public func analyze<Frames: AsyncSequence>(
        target: TrackingTarget, frames: Frames, end: VideoTimestamp? = nil,
        onFrame: (Frame, TrackingStep, [PersonDetection]?) async throws -> Void = { _, _, _ in }
    ) async throws -> Output where Frames.Element == Frame {
        var builder = TrajectoryBuilder(target: target)
        var drift = DriftMonitor(minimumIoU: settings.minimumDetectionIoU, patience: driftPatience)
        var metrics = AnalysisMetrics()
        let clock = ContinuousClock()
        let started = clock.now
        var index = 0

        for try await frame in frames {
            try Task.checkCancellation()
            defer { index += 1 }

            var step: TrackingStep
            if index == 0 {
                try await tracker.start(target: target, in: frame)
                step = .tracked(TrackingObservation(timestamp: frame.timestamp, boundingBox: target.initialBox, confidence: 1))
            } else {
                let before = clock.now
                step = try await tracker.track(in: frame)
                metrics.tracking.add(clock.now - before)
            }
            if case .tracked(let observation) = step, observation.confidence < settings.minimumTrackingConfidence {
                step = .failed(.lost)
            }

            // 검출 주기마다 추적 박스를 검출 결과와 대조한다.
            var detections: [PersonDetection]?
            if settings.detectionInterval > 0, index > 0, index % settings.detectionInterval == 0, case .tracked(let observation) = step {
                let before = clock.now
                let found = try await detector.detect(in: frame)
                metrics.detection.add(clock.now - before)
                detections = found
                switch drift.check(observation.boundingBox, against: found) {
                case .confirmed: metrics.confirmedChecks += 1
                case .unconfirmed: metrics.unconfirmedChecks += 1
                case .none: metrics.emptyChecks += 1
                }
            }
            if drift.isDrifted, case .tracked = step {
                step = .failed(.drifted)
            }

            if index % max(1, settings.trackingInterval) == 0 {
                builder.append(step, at: frame.timestamp)
            }
            try await onFrame(frame, step, detections)
        }

        await tracker.finish()
        metrics.frameCount = index
        let elapsed = clock.now - started
        metrics.totalSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return Output(trajectory: builder.finish(end: end), metrics: metrics)
    }
}
