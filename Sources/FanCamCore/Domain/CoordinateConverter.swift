import Foundation

/// 네 좌표계 사이의 변환을 모은다. 규칙은 Documentation/coordinate-systems.md에 있다.
///
/// - Source: 표시 방향의 픽셀, 원점 왼쪽 위. Domain의 기준이다.
/// - Vision: 0~1 정규화, 원점 왼쪽 아래 (`UnitRect`).
/// - View: 화면의 포인트, 원점 왼쪽 위. 영상은 Aspect Fit으로 그려진다.
/// - Output: 내보낸 영상의 픽셀, 원점 왼쪽 위.
public enum CoordinateConverter {
    // MARK: Vision ↔ Source

    public static func sourceRect(fromVision rect: UnitRect, sourceSize: PixelSize) -> PixelRect {
        PixelRect(
            x: rect.x * sourceSize.width,
            y: (1 - rect.y - rect.height) * sourceSize.height,
            width: rect.width * sourceSize.width,
            height: rect.height * sourceSize.height
        )
    }

    public static func visionRect(fromSource rect: PixelRect, sourceSize: PixelSize) -> UnitRect {
        UnitRect(
            x: rect.x / sourceSize.width,
            y: 1 - (rect.y + rect.height) / sourceSize.height,
            width: rect.width / sourceSize.width,
            height: rect.height / sourceSize.height
        )
    }

    // MARK: Source ↔ View

    /// 영상을 뷰 안에 Aspect Fit으로 그릴 때의 배율과 여백.
    public struct AspectFit: Sendable, Equatable {
        public var scale: Double
        public var offsetX: Double
        public var offsetY: Double

        public init(sourceSize: PixelSize, viewSize: PixelSize) {
            scale = min(viewSize.width / sourceSize.width, viewSize.height / sourceSize.height)
            offsetX = (viewSize.width - sourceSize.width * scale) / 2
            offsetY = (viewSize.height - sourceSize.height * scale) / 2
        }
    }

    public static func viewRect(fromSource rect: PixelRect, sourceSize: PixelSize, viewSize: PixelSize) -> PixelRect {
        let fit = AspectFit(sourceSize: sourceSize, viewSize: viewSize)
        return PixelRect(
            x: fit.offsetX + rect.x * fit.scale,
            y: fit.offsetY + rect.y * fit.scale,
            width: rect.width * fit.scale,
            height: rect.height * fit.scale
        )
    }

    /// 뷰의 점을 Source 좌표로 바꾼다. 레터박스 영역이면 nil이다.
    public static func sourcePoint(fromView point: PixelPoint, sourceSize: PixelSize, viewSize: PixelSize) -> PixelPoint? {
        let fit = AspectFit(sourceSize: sourceSize, viewSize: viewSize)
        let x = (point.x - fit.offsetX) / fit.scale
        let y = (point.y - fit.offsetY) / fit.scale
        guard x >= 0, y >= 0, x <= sourceSize.width, y <= sourceSize.height else { return nil }
        return PixelPoint(x: x, y: y)
    }

    // MARK: Source → Output

    /// Source의 점이 크롭 영역을 `outputSize`로 스케일한 영상에서 어디에 놓이는지.
    public static func outputPoint(fromSource point: PixelPoint, crop: PixelRect, outputSize: PixelSize) -> PixelPoint {
        PixelPoint(
            x: (point.x - crop.x) * outputSize.width / crop.width,
            y: (point.y - crop.y) * outputSize.height / crop.height
        )
    }

    // MARK: 왼쪽 아래 원점

    /// 원점이 왼쪽 위인 사각형을 원점이 왼쪽 아래인 좌표계(Core Image)의 사각형으로 바꾼다.
    /// 같은 식으로 반대 방향도 변환한다.
    public static func flippedVertically(_ rect: PixelRect, containerHeight: Double) -> PixelRect {
        PixelRect(x: rect.x, y: containerHeight - rect.y - rect.height, width: rect.width, height: rect.height)
    }
}

extension CoordinateConverter {
    // MARK: Source → 저장된 방향

    /// 표시 방향(Source)의 사각형을 파일에 저장된 방향의 사각형으로 바꾼다.
    /// 픽셀 버퍼를 직접 읽을 때 쓴다. 두 좌표계 모두 원점은 왼쪽 위다.
    public static func storedRect(fromSource rect: PixelRect, rotation: VideoRotation, storedSize: PixelSize) -> PixelRect {
        switch rotation {
        case .none:
            rect
        case .cw90:
            PixelRect(x: rect.y, y: storedSize.height - rect.maxX, width: rect.height, height: rect.width)
        case .cw180:
            PixelRect(x: storedSize.width - rect.maxX, y: storedSize.height - rect.maxY, width: rect.width, height: rect.height)
        case .cw270:
            PixelRect(x: storedSize.width - rect.maxY, y: rect.x, width: rect.height, height: rect.width)
        }
    }
}
