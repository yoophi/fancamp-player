import Foundation
import Testing
@testable import FanCamCore

@Suite struct WorkFolderNamingTests {
    @Test func provisionalNameUsesStartDateInGivenTimeZone() throws {
        // 2026-12-06 23:15:12 (한국 시간)
        let date = Date(timeIntervalSince1970: 1_796_566_512)
        let seoul = try #require(TimeZone(identifier: "Asia/Seoul")), utc = try #require(TimeZone(identifier: "UTC"))
        #expect(WorkFolderNaming.provisionalDocumentName(date: date, timeZone: seoul) == "팬캠-2026-12-06-231512.fancam")
        #expect(WorkFolderNaming.provisionalDocumentName(date: date, timeZone: utc) == "팬캠-2026-12-06-141512.fancam")
    }

    @Test func documentNameFollowsVideoName() {
        #expect(WorkFolderNaming.documentName(forVideoNamed: "stage.4k.mp4") == "stage.4k.fancam")
        #expect(WorkFolderNaming.documentName(forVideoNamed: "clip") == "clip.fancam")
    }

    @Test func availableNameAddsNumbersUntilFree() {
        let taken: Set<String> = ["a.fancam", "a-2.fancam", "noext"]
        #expect(WorkFolderNaming.available("b.fancam") { taken.contains($0) } == "b.fancam")
        #expect(WorkFolderNaming.available("a.fancam") { taken.contains($0) } == "a-3.fancam")
        #expect(WorkFolderNaming.available("noext") { taken.contains($0) } == "noext-2")
    }

    @Test func projectListsVideoCandidatesInOrder() {
        let document = URL(fileURLWithPath: "/work/new/d.fancam")
        let analysis = AnalysisDocument(
            fingerprint: AssetFingerprint(fileSize: 1, modificationDate: Date(timeIntervalSince1970: 0), contentHash: "h"),
            engine: EngineVersion(detector: "d", tracker: "t", schema: 2), sourceSize: PixelSize(width: 10, height: 10))
        let settings = FanCamProject.Settings(
            reframing: ReframingConfiguration(), preset: "shorts", trackingInterval: 0.1, codec: .h264, showsTrackingOverlay: true, playsTrackedOnly: true)
        // 문서를 만들 때는 /work/old 에 있었고, 영상은 그 옆 media 폴더에 있었다.
        let project = FanCamProject(
            video: URL(fileURLWithPath: "/work/old/media/v.mp4"), documentURL: URL(fileURLWithPath: "/work/old/d.fancam"), analysis: analysis, settings: settings)
        #expect(project.videoRelativePath == "media/v.mp4")
        #expect(project.videoCandidates(documentURL: document).map(\.path) == ["/work/old/media/v.mp4", "/work/new/media/v.mp4", "/work/new/v.mp4"])
    }
}
