import FanCamCore
import Foundation
import Testing
@testable import FanCamMedia

@Suite struct FanCamProjectTests {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fancam-project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func project(video: URL, document: URL) -> FanCamProject {
        let time = VideoTimestamp(seconds: 1.5, timescale: 600)
        let box = PixelRect(x: 10, y: 20, width: 100, height: 200)
        let analysis = AnalysisDocument(
            fingerprint: AssetFingerprint(fileSize: 5, modificationDate: Date(timeIntervalSince1970: 1000), contentHash: "abc"),
            engine: EngineVersion(detector: "d", tracker: "t", schema: 2), sourceSize: PixelSize(width: 3840, height: 2160),
            seeds: [TrackingSeed(timestamp: time, box: box)],
            trajectory: TrackingTrajectory(target: TrackingTarget(trackID: 0, selectedAt: time, initialBox: box)),
            manualBoxes: [TrackingSeed(timestamp: time, box: box)])
        let settings = FanCamProject.Settings(
            reframing: ReframingConfiguration(personMargin: 0.2), preset: "reels", trackingInterval: 0.2, codec: .hevc,
            showsTrackingOverlay: false, playsTrackedOnly: true)
        return FanCamProject(video: video, documentURL: document, analysis: analysis, settings: settings)
    }

    @Test func roundTripsThroughFile() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = folder.appendingPathComponent("edit.fancam")
        let saved = project(video: folder.appendingPathComponent("clips/video.mp4"), document: document)
        try saved.save(to: document)
        let loaded = try FanCamProject.load(from: document)
        #expect(loaded.settings == saved.settings)
        #expect(loaded.analysis.seeds == saved.analysis.seeds)
        #expect(loaded.analysis.manualBoxes == saved.analysis.manualBoxes)
        #expect(loaded.videoRelativePath == "clips/video.mp4")
        #expect(loaded.matches(saved.analysis.fingerprint))
    }

    @Test func findsVideoAfterMovingFolderTogether() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appendingPathComponent("old"), new = folder.appendingPathComponent("new")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: old.appendingPathComponent("video.mp4"))
        let saved = project(video: old.appendingPathComponent("video.mp4"), document: old.appendingPathComponent("edit.fancam"))
        try saved.save(to: old.appendingPathComponent("edit.fancam"))
        try FileManager.default.moveItem(at: old, to: new)
        let loaded = try FanCamProject.load(from: new.appendingPathComponent("edit.fancam"))
        #expect(loaded.resolveVideo(documentURL: new.appendingPathComponent("edit.fancam"))?.path == new.appendingPathComponent("video.mp4").standardizedFileURL.path)
    }

    @Test func missingVideoResolvesToNil() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = folder.appendingPathComponent("edit.fancam")
        #expect(project(video: folder.appendingPathComponent("gone.mp4"), document: document).resolveVideo(documentURL: document) == nil)
    }

    @Test func relativePathClimbsOutOfDocumentFolder() {
        let path = FanCamProject.relativePath(from: URL(fileURLWithPath: "/a/b/docs"), to: URL(fileURLWithPath: "/a/videos/v.mp4"))
        #expect(path == "../../videos/v.mp4")
    }

    @Test func rejectsNewerVersion() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = folder.appendingPathComponent("edit.fancam")
        var saved = project(video: folder.appendingPathComponent("video.mp4"), document: document)
        saved.version = FanCamProject.currentVersion + 1
        try saved.save(to: document)
        #expect(throws: FanCamProject.ProjectError.self) { try FanCamProject.load(from: document) }
    }

    @Test func provisionalFlagIsSavedAndOldDocumentsReadAsNamed() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("v.mp4"), document = folder.appendingPathComponent("d.fancam")
        var made = project(video: video, document: document)
        // 기본은 이름을 정한 문서다. 이전 문서처럼 그 항목이 파일에 없다.
        try made.save(to: document)
        #expect(try FanCamProject.load(from: document).isProvisional == nil)
        #expect(try !String(contentsOf: document, encoding: .utf8).contains("isProvisional"))
        made.isProvisional = true
        try made.save(to: document)
        #expect(try FanCamProject.load(from: document).isProvisional == true)
    }
}

@Suite struct WorkFolderTests {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fancam-work-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func provisionalNameComesFromStartDateAndAvoidsExistingFiles() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // 2026-12-06 23:15:12 (한국 시간)
        let date = Date(timeIntervalSince1970: 1_796_566_512)
        let zone = try #require(TimeZone(identifier: "Asia/Seoul"))
        let first = WorkFolder.provisionalDocumentURL(in: folder, date: date, timeZone: zone)
        #expect(first.lastPathComponent == "팬캠-2026-12-06-231512.fancam")
        try Data().write(to: first)
        let second = WorkFolder.provisionalDocumentURL(in: folder, date: date, timeZone: zone)
        #expect(second.lastPathComponent == "팬캠-2026-12-06-231512-2.fancam")
    }

    @Test func copiesVideoIntoFolderAndLeavesOriginal() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source/clip.mp4"), work = folder.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("video".utf8).write(to: source)

        let copied = try WorkFolder.copyVideo(source, into: work)
        #expect(copied == work.appendingPathComponent("clip.mp4"))
        #expect(try Data(contentsOf: copied) == Data("video".utf8))
        #expect(FileManager.default.fileExists(atPath: source.path))
        // 다시 불러오면 전에 복사한 것을 쓴다. 폴더 안의 영상은 그대로 쓴다.
        #expect(try WorkFolder.copyVideo(source, into: work) == copied)
        #expect(try WorkFolder.copyVideo(copied, into: work) == copied)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path) == ["clip.mp4"])
    }

    @Test func differentVideoWithSameNameGetsNumberedCopy() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let work = folder.appendingPathComponent("work")
        let first = folder.appendingPathComponent("a/clip.mp4"), second = folder.appendingPathComponent("b/clip.mp4")
        for (url, text) in [(first, "one"), (second, "another video")] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        _ = try WorkFolder.copyVideo(first, into: work)
        let copied = try WorkFolder.copyVideo(second, into: work)
        #expect(copied.lastPathComponent == "clip-2.mp4")
        #expect(try Data(contentsOf: work.appendingPathComponent("clip.mp4")) == Data("one".utf8))
    }

    @Test func renameMovesProvisionalDocumentAndReplacesExisting() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let provisional = folder.appendingPathComponent("팬캠-2026-12-06-231512.fancam"), named = folder.appendingPathComponent("원영.fancam")
        try Data("new".utf8).write(to: provisional)
        try Data("old".utf8).write(to: named)
        try WorkFolder.rename(provisional, to: named)
        #expect(!FileManager.default.fileExists(atPath: provisional.path))
        #expect(try Data(contentsOf: named) == Data("new".utf8))
        // 같은 이름으로 옮기라고 하면 아무것도 하지 않는다.
        try WorkFolder.rename(named, to: named)
        #expect(try Data(contentsOf: named) == Data("new".utf8))
    }

    @Test func knowsWhetherVideoIsInsideFolder() throws {
        let folder = URL(fileURLWithPath: "/tmp/work")
        #expect(WorkFolder.contains(URL(fileURLWithPath: "/tmp/work/a.mp4"), in: folder))
        #expect(!WorkFolder.contains(URL(fileURLWithPath: "/tmp/work/sub/a.mp4"), in: folder))
        #expect(!WorkFolder.contains(URL(fileURLWithPath: "/tmp/other/a.mp4"), in: folder))
    }
}
