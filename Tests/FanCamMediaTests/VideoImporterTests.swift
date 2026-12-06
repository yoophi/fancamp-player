import Foundation
import Testing
@testable import FanCamMedia

@Suite struct VideoImporterTests {
    private func plan(video: String, audio: String?) throws -> VideoImporter.Plan {
        var streams = [#"{"codec_type":"video","codec_name":"\#(video)"}"#]
        if let audio { streams.append(#"{"codec_type":"audio","codec_name":"\#(audio)"}"#) }
        let json = #"{"streams":[\#(streams.joined(separator: ","))],"format":{"duration":"324.777000"}}"#
        return try VideoImporter.plan(fromProbe: Data(json.utf8))
    }

    @Test func mkvAndWebmNeedImport() {
        #expect(VideoImporter.needsImport(URL(fileURLWithPath: "/a/b.MKV")))
        #expect(VideoImporter.needsImport(URL(fileURLWithPath: "/a/b.webm")))
        #expect(!VideoImporter.needsImport(URL(fileURLWithPath: "/a/b.mp4")))
    }

    @Test func av1IsReencodedAndAacIsCopied() throws {
        let plan = try plan(video: "av1", audio: "aac")
        #expect(!plan.copiesVideo)
        #expect(plan.copiesAudio)
        #expect(plan.duration == 324.777)
        let arguments = VideoImporter.arguments(source: URL(fileURLWithPath: "/in.mkv"), output: URL(fileURLWithPath: "/out.mp4"), plan: plan)
        #expect(arguments.contains("hevc_videotoolbox"))
        #expect(arguments.contains("passthrough"))
        #expect(arguments.contains("hvc1"))
    }

    @Test func h264IsCopiedAndOpusIsReencoded() throws {
        let plan = try plan(video: "h264", audio: "opus")
        #expect(plan.copiesVideo)
        #expect(!plan.copiesAudio)
        let arguments = VideoImporter.arguments(source: URL(fileURLWithPath: "/in.mkv"), output: URL(fileURLWithPath: "/out.mp4"), plan: plan)
        #expect(!arguments.contains("hevc_videotoolbox"))
        #expect(!arguments.contains("hvc1"))
        #expect(arguments.contains("256k"))
    }

    @Test func fileWithoutVideoIsRejected() {
        #expect(throws: VideoImporter.ImportError.self) {
            try VideoImporter.plan(fromProbe: Data(#"{"streams":[{"codec_type":"audio","codec_name":"aac"}]}"#.utf8))
        }
    }

    @Test func destinationDependsOnNameAndSize() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fancam-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("clip.mkv")
        try Data(repeating: 0, count: 7).write(to: source)
        #expect(VideoImporter(directory: folder).destination(for: source).lastPathComponent == "clip-7.mp4")
    }
}
