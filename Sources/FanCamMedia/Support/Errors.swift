import Foundation

public enum FanCamMediaError: Error, LocalizedError, Equatable {
    case noVideoTrack(URL)
    case unsupportedTransform(String)
    case unexpectedSampleContent
    case readerFailed(String)
    case writerFailed(String)
    case destinationIsSource(URL)
    case destinationExists(URL)
    case emptyCropPath
    case renderFailed(String)
    case modelNotFound(URL)

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack(let url): "영상 트랙이 없다: \(url.path)"
        case .unsupportedTransform(let detail): "지원하지 않는 회전 변환이다: \(detail)"
        case .unexpectedSampleContent: "디코딩한 샘플에 픽셀 버퍼가 없다"
        case .readerFailed(let detail): "영상을 읽지 못했다: \(detail)"
        case .writerFailed(let detail): "영상을 쓰지 못했다: \(detail)"
        case .destinationIsSource(let url): "출력 경로가 원본과 같다: \(url.path)"
        case .destinationExists(let url): "출력 경로에 이미 파일이 있다: \(url.path)"
        case .emptyCropPath: "크롭 경로가 비어 있다"
        case .renderFailed(let detail): "프레임을 그리지 못했다: \(detail)"
        case .modelNotFound(let url): "검출 모델 파일이 없다: \(url.path). Tools/detector/convert.sh로 만든다"
        }
    }
}
