import FanCamCore
import FanCamMedia

/// 앱이 쓰는 포트들. 앱 모델은 이 프로토콜들만 안다.
struct AppDependencies: Sendable {
    var projects: any ProjectStore
    var analysisCache: any AnalysisDocumentStore
    var fingerprints: any VideoFingerprinting
    var inspector: any VideoInspecting
    var importer: any VideoImporting
    var workFolders: any WorkFolderStore
    var tracking: any PersonTrackingService
    var exporter: any VideoExporter
}

extension AppDependencies {
    /// 조립 지점. 포트에 실제 구현(`FanCamMedia`의 어댑터)을 끼운다.
    /// 앱에서 어댑터의 이름을 아는 곳은 여기와 화면 검증(`UITest`)뿐이다. `Tools/check-architecture.sh`가 점검한다.
    static func live() -> AppDependencies {
        let cache = FileAnalysisCache()
        return AppDependencies(
            projects: FileProjectStore(), analysisCache: cache, fingerprints: cache, inspector: AVVideoInspector(),
            importer: FFmpegVideoImporting(), workFolders: FileWorkFolderStore(), tracking: SeedTrackingService(),
            exporter: AssetWriterExporter())
    }
}
