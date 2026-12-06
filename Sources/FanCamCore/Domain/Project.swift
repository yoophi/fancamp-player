import Foundation

/// 한 영상의 팬캠 편집 문서(`.fancam`). 영상 자체는 담지 않고 위치만 적는다.
///
/// 순수한 모델이다. 읽고 쓰는 일은 `ProjectStore` 포트가 한다.
/// 분석 캐시는 영상 지문으로 찾는 임시 저장소이고, 이 문서는 사용자가 이름을 붙여 보관하고 옮길 수 있는 파일이다.
/// 지정한 곳, 자동 추적 결과, 수동 박스, 화면 설정을 함께 담는다. JSON이다.
public struct FanCamProject: Codable, Sendable {
    public static let fileExtension = "fancam"
    public static let currentVersion = 1

    public struct Settings: Codable, Sendable, Equatable {
        public var reframing: ReframingConfiguration
        /// 화면 비율 템플릿의 이름.
        public var preset: String
        public var trackingInterval: Double
        public var codec: ExportConfiguration.Codec
        public var showsTrackingOverlay: Bool
        public var playsTrackedOnly: Bool
        /// 아래 네 항목은 뒤에 더했다. 이전 문서에는 없다.
        /// 출력의 짧은 변(픽셀).
        public var exportShortSide: Int?
        public var exportMaximumFrameRate: Double?
        /// "low", "medium", "high", 또는 인코더에 맡기는 "auto".
        public var exportQuality: String?
        public var exportsTrackedOnly: Bool?

        public init(
            reframing: ReframingConfiguration, preset: String, trackingInterval: Double, codec: ExportConfiguration.Codec,
            showsTrackingOverlay: Bool, playsTrackedOnly: Bool, exportShortSide: Int? = nil, exportMaximumFrameRate: Double? = nil,
            exportQuality: String? = nil, exportsTrackedOnly: Bool? = nil
        ) {
            self.exportShortSide = exportShortSide
            self.exportMaximumFrameRate = exportMaximumFrameRate
            self.exportQuality = exportQuality
            self.exportsTrackedOnly = exportsTrackedOnly
            self.reframing = reframing
            self.preset = preset
            self.trackingInterval = trackingInterval
            self.codec = codec
            self.showsTrackingOverlay = showsTrackingOverlay
            self.playsTrackedOnly = playsTrackedOnly
        }
    }

    public var version: Int
    /// 저장할 때의 영상 절대 경로.
    public var videoPath: String
    /// 문서가 있는 폴더에서 본 영상의 경로. 문서와 영상을 함께 옮겨도 찾을 수 있게 한다.
    public var videoRelativePath: String?
    public var analysis: AnalysisDocument
    public var settings: Settings
    /// 참이면 아직 사용자가 이름을 정하지 않은 문서다. 시작한 날짜로 지은 임시 이름을 쓰고, 저장할 때 이름을 묻는다.
    /// 뒤에 더한 항목이라 이전 문서에는 없다.
    public var isProvisional: Bool?

    public init(video: URL, documentURL: URL, analysis: AnalysisDocument, settings: Settings, isProvisional: Bool = false) {
        self.isProvisional = isProvisional ? true : nil
        self.version = Self.currentVersion
        self.videoPath = video.standardizedFileURL.path
        self.videoRelativePath = Self.relativePath(from: documentURL.deletingLastPathComponent(), to: video)
        self.analysis = analysis
        self.settings = settings
    }

    public enum ProjectError: Error, LocalizedError {
        case newerVersion(Int)

        public var errorDescription: String? {
            switch self {
            case .newerVersion(let version): "이 문서는 더 새로운 버전(\(version))의 앱으로 만들었습니다."
            }
        }
    }

    /// 지문이 같은 영상인지. 수정 시각은 복사하면 바뀌므로 보지 않는다.
    public func matches(_ fingerprint: AssetFingerprint) -> Bool {
        analysis.fingerprint.fileSize == fingerprint.fileSize && analysis.fingerprint.contentHash == fingerprint.contentHash
    }

    /// 영상을 찾을 후보 경로. 적어 둔 절대 경로, 문서 기준 상대 경로, 문서와 같은 폴더의 같은 이름 순서다.
    /// 파일이 실제로 있는지는 저장소(포트)가 본다.
    public func videoCandidates(documentURL: URL) -> [URL] {
        let folder = documentURL.deletingLastPathComponent()
        var candidates = [URL(fileURLWithPath: videoPath)]
        if let videoRelativePath { candidates.append(folder.appendingPathComponent(videoRelativePath).standardizedFileURL) }
        candidates.append(folder.appendingPathComponent(URL(fileURLWithPath: videoPath).lastPathComponent))
        return candidates
    }

    public static func relativePath(from folder: URL, to file: URL) -> String {
        let base = folder.standardizedFileURL.pathComponents
        let target = file.standardizedFileURL.pathComponents
        var common = 0
        while common < min(base.count, target.count - 1), base[common] == target[common] { common += 1 }
        return (Array(repeating: "..", count: base.count - common) + target[common...]).joined(separator: "/")
    }
}

/// 한 영상에 대한 작업 내용. 지정 지점과 추적 경로를 함께 저장한다.
public struct AnalysisDocument: Codable, Sendable {
    public var fingerprint: AssetFingerprint
    public var engine: EngineVersion
    public var sourceSize: PixelSize
    public var seeds: [TrackingSeed]
    /// 자동 추적의 결과. 수동 박스는 여기 섞지 않고 따로 둔다.
    public var trajectory: TrackingTrajectory?
    /// 대상이 가려진 구간에 사용자가 직접 그린 박스. 이전 버전의 파일에는 없다.
    public var manualBoxes: [TrackingSeed]?
    /// 사용자가 지운 수동 구간. 그 안으로는 수동 박스를 잇지 않는다. 뒤에 더한 항목이라 이전 파일에는 없다.
    public var manualGaps: [TimeSpan]?
    /// 사용자가 일부러 비워 둔 구간(공백). 그 안의 추적 결과와 수동 박스는 쓰지 않는다. 뒤에 더한 항목이라 이전 파일에는 없다.
    public var blanks: [TimeSpan]?

    public init(
        fingerprint: AssetFingerprint, engine: EngineVersion, sourceSize: PixelSize, seeds: [TrackingSeed] = [],
        trajectory: TrackingTrajectory? = nil, manualBoxes: [TrackingSeed]? = nil, manualGaps: [TimeSpan]? = nil,
        blanks: [TimeSpan]? = nil
    ) {
        self.blanks = (blanks?.isEmpty ?? true) ? nil : blanks
        self.manualGaps = (manualGaps?.isEmpty ?? true) ? nil : manualGaps
        self.manualBoxes = manualBoxes
        self.fingerprint = fingerprint
        self.engine = engine
        self.sourceSize = sourceSize
        self.seeds = seeds
        self.trajectory = trajectory
    }
}
