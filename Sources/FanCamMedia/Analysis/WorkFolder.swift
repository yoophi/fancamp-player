import FanCamCore
import Foundation

/// 한 영상의 작업 폴더. 영상의 복사본(또는 변환한 영상)과 팬캠 문서(`.fancam`)를 함께 둔다.
///
/// 원본 영상은 건드리지 않는다. 작업 폴더 안의 영상을 열어 작업하므로 폴더째 옮겨도 문서가 영상을 찾는다.
public enum WorkFolder {
    /// 새 팬캠 문서의 임시 이름. 시작한 날짜와 시각으로 짓는다. 사용자가 저장할 때 이름을 정한다.
    ///
    /// 같은 이름이 이미 있으면 뒤에 번호를 붙인다.
    public static func provisionalDocumentURL(in folder: URL, date: Date = Date(), timeZone: TimeZone = .current) -> URL {
        available(folder.appendingPathComponent(WorkFolderNaming.provisionalDocumentName(date: date, timeZone: timeZone)))
    }

    /// 영상 이름으로 정하는 기본 작업 폴더. `~/Movies/AutoFanCam/<영상 이름>/`.
    public static func defaultFolder(forVideo video: URL) -> URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AutoFanCam", isDirectory: true)
            .appendingPathComponent(video.deletingPathExtension().lastPathComponent, isDirectory: true)
    }

    /// 영상이 이미 그 폴더 바로 안에 있는지.
    public static func contains(_ video: URL, in folder: URL) -> Bool {
        video.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path
            == folder.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// 영상을 작업 폴더에 복사하고 복사본의 위치를 돌려준다. 원본은 그대로다.
    ///
    /// - 이미 폴더 안에 있는 영상이면 그대로 쓴다.
    /// - 같은 이름과 같은 크기의 파일이 있으면 전에 복사한 것으로 보고 그대로 쓴다.
    /// - 같은 이름의 다른 파일이 있으면 이름 뒤에 번호를 붙여 복사한다.
    public static func copyVideo(_ source: URL, into folder: URL) throws -> URL {
        let fileManager = FileManager.default
        if contains(source, in: folder) { return source }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(source.lastPathComponent)
        if fileManager.fileExists(atPath: target.path) {
            if size(of: target) == size(of: source) { return target }
        }
        let destination = available(target)
        // 쓰다 만 파일이 영상처럼 보이지 않게 임시 이름으로 복사한 뒤 이름을 바꾼다.
        let partial = folder.appendingPathComponent(".\(destination.lastPathComponent).partial")
        try? fileManager.removeItem(at: partial)
        do {
            try fileManager.copyItem(at: source, to: partial)
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
        return destination
    }

    /// 임시 이름의 문서를 사용자가 정한 이름으로 옮긴다. 그 자리에 파일이 있으면 바꾼다.
    public static func rename(_ provisional: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        guard provisional.standardizedFileURL != destination.standardizedFileURL else { return }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: provisional)
        } else {
            try fileManager.moveItem(at: provisional, to: destination)
        }
    }

    /// 그 이름이 비어 있으면 그대로, 아니면 "이름-2", "이름-3"처럼 번호를 붙인 빈 이름을 준다.
    public static func available(_ url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let name = WorkFolderNaming.available(url.lastPathComponent) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        return folder.appendingPathComponent(name)
    }

    private static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }
}

/// `WorkFolderStore` 포트의 구현. 실제 파일 시스템에서 일한다.
public struct FileWorkFolderStore: WorkFolderStore {
    public init() {}

    public func createFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    public func contains(_ video: URL, in folder: URL) -> Bool { WorkFolder.contains(video, in: folder) }
    public func copyVideo(_ source: URL, into folder: URL) throws -> URL { try WorkFolder.copyVideo(source, into: folder) }
    public func provisionalDocumentURL(in folder: URL, date: Date) -> URL { WorkFolder.provisionalDocumentURL(in: folder, date: date) }

    public func suggestedDocumentURL(in folder: URL, forVideo video: URL) -> URL {
        WorkFolder.available(folder.appendingPathComponent(WorkFolderNaming.documentName(forVideoNamed: video.lastPathComponent)))
    }

    public func rename(_ document: URL, to destination: URL) throws { try WorkFolder.rename(document, to: destination) }
}
