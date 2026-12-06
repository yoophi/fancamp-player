import CryptoKit
import FanCamCore
import Foundation

/// 분석 결과를 영상마다 JSON 파일 하나로 저장한다.
///
/// 원본 파일이 바뀌었거나(지문이 다름) 분석 엔진 버전이 다르면 저장된 결과를 쓰지 않는다.
public struct FileAnalysisCache: AnalysisDocumentStore, VideoFingerprinting {
    public let directory: URL

    public init(directory: URL? = nil) {
        // `FANCAM_CACHE_DIR`로 폴더를 바꿀 수 있다. 화면 검증처럼 사용자의 캐시를 건드리면 안 되는 실행에 쓴다.
        self.directory = directory
            ?? ProcessInfo.processInfo.environment["FANCAM_CACHE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("fancam/analysis", isDirectory: true)
    }

    /// 파일 크기, 수정 시각, 앞부분 1 MiB의 해시로 원본을 식별한다. 파일 전체를 읽지 않는다.
    public static func fingerprint(of url: URL) throws -> AssetFingerprint {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 1 << 20) ?? Data()
        let hash = SHA256.hash(data: head).map { String(format: "%02x", $0) }.joined()
        return AssetFingerprint(
            fileSize: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            modificationDate: attributes[.modificationDate] as? Date ?? .distantPast, contentHash: hash)
    }

    public func fingerprint(of url: URL) throws -> AssetFingerprint { try Self.fingerprint(of: url) }

    private func file(for fingerprint: AssetFingerprint) -> URL {
        directory.appendingPathComponent("\(fingerprint.contentHash.prefix(32))-\(fingerprint.fileSize).json")
    }

    /// 지문이나 엔진 버전이 다르면 nil을 준다.
    public func load(fingerprint: AssetFingerprint, engine: EngineVersion) -> AnalysisDocument? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file(for: fingerprint)),
              let document = try? decoder.decode(AnalysisDocument.self, from: data),
              document.engine == engine,
              document.fingerprint.fileSize == fingerprint.fileSize,
              document.fingerprint.contentHash == fingerprint.contentHash,
              abs(document.fingerprint.modificationDate.timeIntervalSince(fingerprint.modificationDate)) < 1 else { return nil }
        return document
    }

    public func save(_ document: AnalysisDocument) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(document).write(to: file(for: document.fingerprint), options: .atomic)
    }
}
