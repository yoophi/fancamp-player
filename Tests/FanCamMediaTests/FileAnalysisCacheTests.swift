import FanCamCore
import Foundation
import Testing

@testable import FanCamMedia

@Suite struct FileAnalysisCacheTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fancam-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func invalidatesWhenSourceOrEngineChanges() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("video.bin")
        try Data(repeating: 1, count: 4096).write(to: source)
        let cache = FileAnalysisCache(directory: folder.appendingPathComponent("cache"))
        let engine = EngineVersion(detector: "d1", tracker: "t1", schema: 2)
        let fingerprint = try FileAnalysisCache.fingerprint(of: source)
        let seed = TrackingSeed(timestamp: VideoTimestamp(seconds: 1), box: PixelRect(x: 1, y: 2, width: 3, height: 4))
        try cache.save(AnalysisDocument(fingerprint: fingerprint, engine: engine, sourceSize: PixelSize(width: 100, height: 50), seeds: [seed]))

        // 같은 파일, 같은 엔진이면 그대로 읽는다.
        #expect(cache.load(fingerprint: fingerprint, engine: engine)?.seeds == [seed])
        // 엔진 버전이 다르면 쓰지 않는다.
        #expect(cache.load(fingerprint: fingerprint, engine: EngineVersion(detector: "d2", tracker: "t1", schema: 2)) == nil)
        // 원본 내용이 바뀌면 쓰지 않는다.
        try Data(repeating: 2, count: 4096).write(to: source)
        #expect(cache.load(fingerprint: try FileAnalysisCache.fingerprint(of: source), engine: engine) == nil)
    }
}
