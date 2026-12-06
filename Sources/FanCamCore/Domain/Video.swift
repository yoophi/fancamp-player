import Foundation

/// 표시할 때 시계 방향으로 돌려야 하는 각도.
public enum VideoRotation: Int, Codable, Sendable, CaseIterable {
    case none = 0
    case cw90 = 90
    case cw180 = 180
    case cw270 = 270

    /// 저장된 크기에 회전을 적용한 크기. Source 좌표계의 크기다.
    public func displaySize(forStored stored: PixelSize) -> PixelSize {
        switch self {
        case .none, .cw180: stored
        case .cw90, .cw270: PixelSize(width: stored.height, height: stored.width)
        }
    }
}

public struct VideoMetadata: Codable, Sendable, Equatable {
    /// 파일에 저장된 크기.
    public var storedSize: PixelSize
    /// 회전을 적용한 크기. Source 좌표계의 크기다.
    public var displaySize: PixelSize
    public var rotation: VideoRotation
    public var duration: VideoTimestamp
    public var nominalFrameRate: Double
    public var isVariableFrameRate: Bool
    public var videoCodec: String
    public var audioTrackCount: Int
    public var audioCodecs: [String]
    public var colorPrimaries: String?
    public var transferFunction: String?
    public var yCbCrMatrix: String?

    public init(
        storedSize: PixelSize, rotation: VideoRotation, duration: VideoTimestamp,
        nominalFrameRate: Double, isVariableFrameRate: Bool, videoCodec: String,
        audioTrackCount: Int, audioCodecs: [String] = [],
        colorPrimaries: String? = nil, transferFunction: String? = nil, yCbCrMatrix: String? = nil
    ) {
        self.storedSize = storedSize
        self.displaySize = rotation.displaySize(forStored: storedSize)
        self.rotation = rotation
        self.duration = duration
        self.nominalFrameRate = nominalFrameRate
        self.isVariableFrameRate = isVariableFrameRate
        self.videoCodec = videoCodec
        self.audioTrackCount = audioTrackCount
        self.audioCodecs = audioCodecs
        self.colorPrimaries = colorPrimaries
        self.transferFunction = transferFunction
        self.yCbCrMatrix = yCbCrMatrix
    }
}

/// 캐시가 같은 원본을 가리키는지 판단하는 데 쓴다.
public struct AssetFingerprint: Codable, Sendable, Hashable {
    public var fileSize: Int64
    public var modificationDate: Date
    /// 파일 앞뒤 일부의 해시.
    public var contentHash: String

    public init(fileSize: Int64, modificationDate: Date, contentHash: String) {
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.contentHash = contentHash
    }
}

public struct VideoAsset: Codable, Sendable {
    public var url: URL
    public var fingerprint: AssetFingerprint
    public var metadata: VideoMetadata

    public init(url: URL, fingerprint: AssetFingerprint, metadata: VideoMetadata) {
        self.url = url
        self.fingerprint = fingerprint
        self.metadata = metadata
    }
}
