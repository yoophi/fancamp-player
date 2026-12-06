import Foundation

// 앱(구동 어댑터)이 바깥 세계를 쓰는 통로. 앱은 이 프로토콜만 알고, 구현은 `FanCamMedia`에 있다.
// 조립은 앱의 조립 지점(Composition) 한 곳에서 한다.

/// 팬캠 문서를 읽고 쓴다.
public protocol ProjectStore: Sendable {
    func load(from url: URL) throws -> FanCamProject
    func save(_ project: FanCamProject, to url: URL) throws
    /// 문서가 가리키는 영상 중 실제로 있는 것을 찾는다.
    func resolveVideo(of project: FanCamProject, documentURL: URL) -> URL?
    /// 문서 파일을 지운다. 없으면 아무것도 하지 않는다.
    func remove(_ url: URL)
}

/// 문서 없이 연 영상의 분석 결과를 영상 지문으로 저장하고 읽는다.
public protocol AnalysisDocumentStore: Sendable {
    /// 지문이나 엔진 버전이 다르면 nil을 준다.
    func load(fingerprint: AssetFingerprint, engine: EngineVersion) -> AnalysisDocument?
    func save(_ document: AnalysisDocument) throws
}

/// 영상 파일을 식별하는 지문을 만든다.
public protocol VideoFingerprinting: Sendable {
    func fingerprint(of url: URL) throws -> AssetFingerprint
}

/// 영상의 메타데이터를 읽는다.
public protocol VideoInspecting: Sendable {
    func metadata(of url: URL) async throws -> VideoMetadata
}

/// 그대로 열 수 없는 영상(MKV 등)을 열 수 있는 형식으로 바꿔 가져온다. 원본은 건드리지 않는다.
public protocol VideoImporting: Sendable {
    /// 변환해야 열 수 있는 영상인지.
    func needsImport(_ url: URL) -> Bool
    /// 무엇을 할지 사람이 읽을 말로 준다(예: "av1를 HEVC로 다시 인코딩합니다"). 알 수 없으면 nil이다.
    func summary(for source: URL) async -> String?
    /// 변환해 `folder`에 둔다. `folder`가 nil이면 기본 위치에 둔다. 이미 변환한 파일이 있으면 그것을 준다.
    func importVideo(_ source: URL, into folder: URL?, progress: @escaping @Sendable (Double) -> Void) async throws -> URL
}

/// 작업 폴더의 파일을 다룬다. 영상의 복사본과 팬캠 문서를 한 폴더에 둔다.
public protocol WorkFolderStore: Sendable {
    func createFolder(_ folder: URL) throws
    /// 영상이 그 폴더 바로 안에 있는지.
    func contains(_ video: URL, in folder: URL) -> Bool
    /// 영상을 폴더로 복사하고 복사본의 위치를 준다. 이미 안에 있거나 전에 복사했으면 그것을 준다.
    func copyVideo(_ source: URL, into folder: URL) throws -> URL
    /// 임시 이름의 새 문서 위치. 같은 이름이 있으면 번호를 붙인다.
    func provisionalDocumentURL(in folder: URL, date: Date) -> URL
    /// 영상 이름으로 지은, 아직 쓰이지 않은 문서 위치.
    func suggestedDocumentURL(in folder: URL, forVideo video: URL) -> URL
    /// 문서를 다른 이름으로 옮긴다. 그 자리에 파일이 있으면 바꾼다.
    func rename(_ document: URL, to destination: URL) throws
}

/// 한 프레임에서 찾은 인물들.
public struct DetectedPeople: Sendable {
    /// 검출한 프레임의 Presentation Timestamp.
    public var timestamp: VideoTimestamp
    public var detections: [PersonDetection]

    public init(timestamp: VideoTimestamp, detections: [PersonDetection]) {
        self.timestamp = timestamp
        self.detections = detections
    }
}

/// 인물을 찾고, 지정한 한 명을 추적한다.
public protocol PersonTrackingService: Sendable {
    /// 검출기를 준비하고 그 이름을 준다. 여러 번 불러도 한 번만 준비한다.
    func prepare() async -> String
    /// 분석 엔진의 버전. 저장한 결과가 지금 엔진의 것인지 가리는 데 쓴다. 준비 전이면 nil이다.
    func engine(sampleInterval: Double) -> EngineVersion?
    /// `seconds`초이거나 그 바로 뒤의 프레임에서 인물을 찾는다. 프레임이 없으면 nil이다.
    func detectPeople(in video: URL, atOrAfter seconds: Double) async throws -> DetectedPeople?
    /// 지정 지점부터 `span`의 끝까지 시간 순서대로 추적한다.
    func trackForward(
        seed: TrackingSeed, in span: TimeSpan, video: URL, sampleInterval: Double, stop: StopFlag, progress: @escaping TrackingProgress
    ) async throws -> TrackingSegment
    /// 지정 지점에서 과거 쪽으로 `earliest`까지 추적한다. 대상을 놓치면 거기서 끝낸다.
    func trackBackward(
        seed: TrackingSeed, to earliest: VideoTimestamp, video: URL, sampleInterval: Double, stop: StopFlag, progress: @escaping TrackingProgress
    ) async throws -> TrackingSegment
}
