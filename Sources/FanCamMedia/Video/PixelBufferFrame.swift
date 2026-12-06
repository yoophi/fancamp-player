import CoreVideo
import FanCamCore
import ImageIO

/// 디코딩한 프레임 하나. 픽셀 버퍼는 파일에 저장된 방향 그대로다.
public struct PixelBufferFrame: VideoFrame {
    public let timestamp: VideoTimestamp
    /// 저장된 방향의 픽셀. 복사하지 않고 참조로 넘긴다.
    public let pixelBuffer: CVReadOnlyPixelBuffer
    /// 표시 방향으로 만들려면 적용해야 하는 방향.
    public let orientation: CGImagePropertyOrientation
    /// 회전을 적용한 크기. Source 좌표계의 크기다.
    public let displaySize: PixelSize

    public init(timestamp: VideoTimestamp, pixelBuffer: CVReadOnlyPixelBuffer, orientation: CGImagePropertyOrientation, displaySize: PixelSize) {
        self.timestamp = timestamp
        self.pixelBuffer = pixelBuffer
        self.orientation = orientation
        self.displaySize = displaySize
    }
}

extension VideoRotation {
    /// 저장된 방향의 이미지를 표시 방향으로 만드는 EXIF 방향.
    public var imageOrientation: CGImagePropertyOrientation {
        switch self {
        case .none: .up
        case .cw90: .right
        case .cw180: .down
        case .cw270: .left
        }
    }

    /// 트랙의 `preferredTransform`에서 회전을 구한다. 90도 단위가 아니거나 반전이 섞여 있으면 오류다.
    public init(preferredTransform t: CGAffineTransform) throws {
        func near(_ value: CGFloat, _ target: CGFloat) -> Bool { abs(value - target) < 0.001 }
        if near(t.a, 1), near(t.b, 0), near(t.c, 0), near(t.d, 1) {
            self = .none
        } else if near(t.a, 0), near(t.b, 1), near(t.c, -1), near(t.d, 0) {
            self = .cw90
        } else if near(t.a, -1), near(t.b, 0), near(t.c, 0), near(t.d, -1) {
            self = .cw180
        } else if near(t.a, 0), near(t.b, -1), near(t.c, 1), near(t.d, 0) {
            self = .cw270
        } else {
            throw FanCamMediaError.unsupportedTransform("a=\(t.a) b=\(t.b) c=\(t.c) d=\(t.d)")
        }
    }
}
