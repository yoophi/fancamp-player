import FanCamCore
import Foundation
import Synchronization

/// 지정 지점 하나에서 시작해 대상을 추적한다. 앱이 쓴다.
///
/// 앞쪽(미래)으로는 구간의 끝까지 가며, 놓치면 다시 나타나는지 찾는다.
/// 뒤쪽(과거)으로는 대상을 놓칠 때까지만 간다.
public struct SeedTracking: Sendable {
    public typealias Output = TrackingSegment
    public typealias Progress = TrackingProgress

    public let detector: AnyPersonDetector
    public var configuration: TargetAssociator.Configuration
    /// 추적할 프레임 사이의 최소 간격(초). 0이면 모든 프레임을 추적한다.
    /// 사이의 프레임은 크롭 경로를 만들 때 앞뒤 위치를 시간으로 보간해 채운다.
    public var sampleInterval: Double

    public init(detector: AnyPersonDetector, configuration: TargetAssociator.Configuration = .init(), sampleInterval: Double = 0) {
        self.detector = detector
        self.configuration = configuration
        self.sampleInterval = max(0, sampleInterval)
        // 간격이 길면 검출 한두 번을 놓친 것만으로 잃었다고 판단하지 않도록 이어 가는 시간을 늘린다.
        self.configuration.bridgeSeconds = max(configuration.bridgeSeconds, 3 * self.sampleInterval)
    }

    /// 간격에 맞춰 이 프레임을 추적할지 정한다. 반 프레임 정도의 오차는 허용한다.
    private func takes(_ time: VideoTimestamp, after last: VideoTimestamp?) -> Bool {
        guard sampleInterval > 0, let last else { return true }
        return abs(time.seconds(since: last)) >= sampleInterval - 0.004
    }

    public var engine: EngineVersion {
        EngineVersion(detector: detector.version, tracker: AppearanceAssociationTracker(detector: detector).version, schema: 2)
    }

    /// 지정 지점부터 `span`의 끝까지 시간 순서대로 추적한다.
    ///
    /// - Parameters:
    ///   - seed: 대상을 지정한 프레임의 시각과 박스. 시각은 실제 프레임의 Presentation Timestamp여야 한다.
    ///   - span: 추적할 구간. `seed.timestamp`에서 시작한다.
    public func trackForward(
        seed: TrackingSeed, in span: TimeSpan, video: URL, stop: StopFlag = StopFlag(), progress: @escaping Progress = { _, _, _ in }
    ) async throws -> Output {
        let provider = AssetReaderFrameProvider(url: video)
        let tracker = AppearanceAssociationTracker(detector: detector, configuration: configuration)
        // 매 프레임 검출하는 방식이라 검출 대조 검사는 끈다.
        let settings = AnalysisSettings(detectionInterval: 0, minimumTrackingConfidence: 0)
        let analyzer = TrackingAnalyzer(detector: detector, tracker: tracker, settings: settings)
        let target = TrackingTarget(trackID: 0, selectedAt: seed.timestamp, initialBox: seed.box)
        let lastTaken = Mutex<VideoTimestamp?>(nil)
        let frames = try provider.frames(in: span)
            .filter { frame in
                guard frame.timestamp >= span.start && frame.timestamp < span.end else { return false }
                // 디코딩은 순서대로 모두 하지만, 검출과 추적은 간격에 맞는 프레임에서만 한다.
                return lastTaken.withLock { last in
                    guard takes(frame.timestamp, after: last) else { return false }
                    last = frame.timestamp
                    return true
                }
            }
            .prefix { _ in !stop.isStopped }
        let length = max(span.duration, 0.001)
        let last = Mutex(span.start)
        let output = try await analyzer.analyze(target: target, frames: frames, end: span.end) { frame, step, _ in
            try Task.checkCancellation()
            last.withLock { $0 = frame.timestamp }
            var box: PixelRect?
            if case .tracked(let observation) = step { box = observation.boundingBox }
            progress(min(1, frame.timestamp.seconds(since: span.start) / length), frame.timestamp, box)
        }
        guard stop.isStopped else { return Output(trajectory: output.trajectory, covered: span) }
        // 멈춘 프레임까지만 처리한 것으로 본다. 그 뒤는 건드리지 않는다.
        let reached = last.withLock { $0 }
        let end = VideoTimestamp(value: reached.value + 1, timescale: reached.timescale)
        return Output(trajectory: output.trajectory, covered: TimeSpan(start: span.start, end: end))
    }

    /// 지정 지점에서 시간을 거슬러 `earliest`까지 추적한다. 대상을 놓치면 거기서 끝낸다.
    ///
    /// 영상은 거꾸로 읽을 수 없으므로 짧은 구간씩 앞으로 읽어 프레임마다 검출 결과와 외형만 남기고,
    /// 그 기록을 거꾸로 훑으며 대상을 고른다. 프레임 자체는 구간을 넘겨 들고 있지 않는다.
    public func trackBackward(
        seed: TrackingSeed, to earliest: VideoTimestamp, video: URL, stop: StopFlag = StopFlag(), progress: @escaping Progress = { _, _, _ in }
    ) async throws -> Output {
        let provider = AssetReaderFrameProvider(url: video)
        let reidentifier = AppearanceAssociationTracker.makeReIdentifier()
        let target = TrackingTarget(trackID: 0, selectedAt: seed.timestamp, initialBox: seed.box)
        let empty = Output(trajectory: TrackingTrajectory(target: target), covered: TimeSpan(start: seed.timestamp, end: seed.timestamp))
        let seedSpan = TimeSpan(start: seed.timestamp, end: VideoTimestamp(seconds: seed.timestamp.seconds + 1))
        guard seed.timestamp > earliest,
              let seedFrame = try await provider.frames(in: seedSpan).first(where: { $0.timestamp >= seed.timestamp }) else { return empty }

        let anchor = try await reidentifier.describe(seed.box, in: seedFrame)
        var model = anchor
        // 연관 로직은 시간이 앞으로 흐른다고 가정한다. 지정 시각을 기준으로 시각을 뒤집어 넘긴다.
        let mirrored = { (time: VideoTimestamp) in VideoTimestamp(seconds: 2 * seed.timestamp.seconds - time.seconds, timescale: 60000) }
        var associator = TargetAssociator(initialBox: seed.box, at: mirrored(seed.timestamp), configuration: configuration)

        let chunkSeconds = 1.5
        let total = max(seed.timestamp.seconds(since: earliest), 0.001)
        var observations: [TrackingObservation] = []
        var reached = seed.timestamp
        var chunkEnd = seed.timestamp

        chunks: while chunkEnd > earliest, !stop.isStopped {
            let chunkStart = max(earliest, VideoTimestamp(seconds: chunkEnd.seconds - chunkSeconds, timescale: 60000))
            // 이 구간의 프레임마다 검출된 사람의 박스와 외형을 모은다.
            var records: [(time: VideoTimestamp, people: [(box: PixelRect, descriptor: ColorHistogramReIdentifier.Descriptor)])] = []
            for try await frame in provider.frames(in: TimeSpan(start: chunkStart, end: chunkEnd))
            where frame.timestamp >= chunkStart && frame.timestamp < chunkEnd {
                try Task.checkCancellation()
                guard takes(frame.timestamp, after: records.last?.time) else { continue }
                var people: [(PixelRect, ColorHistogramReIdentifier.Descriptor)] = []
                for detection in try await detector.detect(in: frame) {
                    people.append((detection.boundingBox, try await reidentifier.describe(detection.boundingBox, in: frame)))
                }
                records.append((frame.timestamp, people))
            }
            // 거꾸로 훑으며 대상을 고른다.
            for record in records.reversed() {
                if stop.isStopped { break chunks }
                let candidates = record.people.map { person in
                    TargetAssociator.Candidate(
                        box: person.box,
                        similarity: min(reidentifier.similarity(model, person.descriptor), reidentifier.similarity(anchor, person.descriptor)))
                }
                let fraction = min(1, seed.timestamp.seconds(since: record.time) / total)
                switch associator.step(candidates: candidates, at: mirrored(record.time)) {
                case .matched(let index, let box, let similarity, let updatesModel):
                    if updatesModel { model = model.blended(with: record.people[index].descriptor, rate: 0.1) }
                    observations.append(TrackingObservation(timestamp: record.time, boundingBox: box, confidence: similarity))
                    progress(fraction, record.time, box)
                case .bridged(let box):
                    observations.append(TrackingObservation(timestamp: record.time, boundingBox: box, confidence: 0.5))
                    progress(fraction, record.time, box)
                case .failed:
                    // 과거 쪽은 놓치면 끝낸다. 다시 잡으려 하지 않는다.
                    progress(1, record.time, nil)
                    break chunks
                }
                reached = record.time
            }
            chunkEnd = chunkStart
        }
        let trajectory = TrackingTrajectory(target: target, observations: observations.reversed())
        return Output(trajectory: trajectory, covered: TimeSpan(start: reached, end: seed.timestamp))
    }
}

/// 검출 모델 파일을 찾는다.
public enum DetectorModelLocator {
    /// 찾는 순서: 환경 변수 `FANCAM_MODEL`, 현재 폴더의 `Models/`, 앱 번들의 `Resources/Models/`,
    /// `~/Library/Application Support/FanCam/Models/`.
    public static func find() -> URL? {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let path = ProcessInfo.processInfo.environment["FANCAM_MODEL"] { candidates.append(URL(fileURLWithPath: path)) }
        var folders = [URL(fileURLWithPath: fileManager.currentDirectoryPath).appendingPathComponent("Models")]
        // 설치한 앱은 현재 폴더가 프로젝트가 아니므로 번들에 넣어 둔 모델을 쓴다.
        if let resources = Bundle.main.resourceURL { folders.append(resources.appendingPathComponent("Models")) }
        if let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            folders.append(support.appendingPathComponent("FanCam/Models"))
        }
        for folder in folders {
            for name in ["yolo11s.mlpackage", "yolo11m.mlpackage"] { candidates.append(folder.appendingPathComponent(name)) }
        }
        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }

    /// 모델이 있으면 Core ML 검출기를, 없으면 Vision 검출기를 준다.
    public static func makeDetector() async -> AnyPersonDetector {
        if let url = find(), let detector = try? await CoreMLPersonDetector(modelURL: url) {
            return AnyPersonDetector(detector)
        }
        return AnyPersonDetector(VisionPersonDetector())
    }
}

/// `PersonTrackingService` 포트의 구현. 검출 모델을 찾아 검출기를 만들고 `SeedTracking`으로 추적한다.
public final class SeedTrackingService: PersonTrackingService {
    private let detector = Mutex<AnyPersonDetector?>(nil)

    public init() {}

    public func prepare() async -> String {
        if let ready = detector.withLock({ $0 }) { return ready.version }
        let made = await DetectorModelLocator.makeDetector()
        // 동시에 두 번 준비했으면 먼저 만든 것을 쓴다.
        return detector.withLock { current in
            if current == nil { current = made }
            return current?.version ?? made.version
        }
    }

    private func tracking(sampleInterval: Double) -> SeedTracking? {
        detector.withLock { $0 }.map { SeedTracking(detector: $0, sampleInterval: sampleInterval) }
    }

    private func readyTracking(sampleInterval: Double) async -> SeedTracking {
        if let tracking = tracking(sampleInterval: sampleInterval) { return tracking }
        _ = await prepare()
        return tracking(sampleInterval: sampleInterval)!
    }

    public func engine(sampleInterval: Double) -> EngineVersion? {
        tracking(sampleInterval: sampleInterval)?.engine
    }

    public func detectPeople(in video: URL, atOrAfter seconds: Double) async throws -> DetectedPeople? {
        let detector = await readyTracking(sampleInterval: 0).detector
        guard let frame = try await AssetReaderFrameProvider(url: video).frame(atOrAfter: max(0, seconds)) else { return nil }
        return DetectedPeople(timestamp: frame.timestamp, detections: try await detector.detect(in: frame))
    }

    public func trackForward(
        seed: TrackingSeed, in span: TimeSpan, video: URL, sampleInterval: Double, stop: StopFlag, progress: @escaping TrackingProgress
    ) async throws -> TrackingSegment {
        try await readyTracking(sampleInterval: sampleInterval).trackForward(seed: seed, in: span, video: video, stop: stop, progress: progress)
    }

    public func trackBackward(
        seed: TrackingSeed, to earliest: VideoTimestamp, video: URL, sampleInterval: Double, stop: StopFlag, progress: @escaping TrackingProgress
    ) async throws -> TrackingSegment {
        try await readyTracking(sampleInterval: sampleInterval).trackBackward(seed: seed, to: earliest, video: video, stop: stop, progress: progress)
    }
}
