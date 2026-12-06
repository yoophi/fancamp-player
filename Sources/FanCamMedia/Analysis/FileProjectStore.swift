import FanCamCore
import Foundation

/// 팬캠 문서를 JSON 파일로 읽고 쓴다. `ProjectStore` 포트의 구현이다.
public struct FileProjectStore: ProjectStore {
    public init() {}

    public func load(from url: URL) throws -> FanCamProject {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let project = try decoder.decode(FanCamProject.self, from: Data(contentsOf: url))
        guard project.version <= FanCamProject.currentVersion else { throw FanCamProject.ProjectError.newerVersion(project.version) }
        return project
    }

    public func save(_ project: FanCamProject, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(project).write(to: url, options: .atomic)
    }

    public func resolveVideo(of project: FanCamProject, documentURL: URL) -> URL? {
        project.videoCandidates(documentURL: documentURL).first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

/// 파일을 바로 다루는 쪽(CLI, 테스트)을 위한 짧은 이름.
extension FanCamProject {
    public static func load(from url: URL) throws -> FanCamProject { try FileProjectStore().load(from: url) }
    public func save(to url: URL) throws { try FileProjectStore().save(self, to: url) }
    public func resolveVideo(documentURL: URL) -> URL? { FileProjectStore().resolveVideo(of: self, documentURL: documentURL) }
}
