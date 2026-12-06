import Foundation

/// 픽셀 단위의 크기. Source 또는 Output 좌표계에서 쓴다.
public struct PixelSize: Codable, Sendable, Hashable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// 픽셀 단위의 점. 원점은 왼쪽 위, Y축은 아래 방향이다.
public struct PixelPoint: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// 픽셀 단위의 사각형. 원점은 왼쪽 위, Y축은 아래 방향이다.
public struct PixelRect: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var area: Double { max(0, width) * max(0, height) }
    public var center: PixelPoint { PixelPoint(x: midX, y: midY) }

    public func contains(_ point: PixelPoint) -> Bool {
        point.x >= x && point.x <= maxX && point.y >= y && point.y <= maxY
    }

    /// 두 사각형이 겹치는 영역. 겹치지 않으면 nil이다.
    public func intersection(_ other: PixelRect) -> PixelRect? {
        let left = max(x, other.x)
        let top = max(y, other.y)
        let right = min(maxX, other.maxX)
        let bottom = min(maxY, other.maxY)
        guard right > left, bottom > top else { return nil }
        return PixelRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Intersection over Union. 0에서 1 사이다.
    public func iou(_ other: PixelRect) -> Double {
        guard let overlap = intersection(other)?.area else { return 0 }
        let union = area + other.area - overlap
        return union > 0 ? overlap / union : 0
    }

    /// 크기를 바꾸지 않고 `bounds` 안으로 옮긴다. `bounds`보다 크면 왼쪽 위에 맞춘다.
    public func moved(inside bounds: PixelSize) -> PixelRect {
        var result = self
        result.x = min(max(0, x), max(0, bounds.width - width))
        result.y = min(max(0, y), max(0, bounds.height - height))
        return result
    }

    /// 두 사각형 사이를 선형 보간한다. `t`가 0이면 자신, 1이면 `other`다.
    public func interpolated(to other: PixelRect, t: Double) -> PixelRect {
        PixelRect(
            x: x + (other.x - x) * t,
            y: y + (other.y - y) * t,
            width: width + (other.width - width) * t,
            height: height + (other.height - height) * t
        )
    }
}

/// 0~1로 정규화한 사각형. 원점은 왼쪽 아래, Y축은 위 방향이다.
/// Vision이 쓰는 좌표계와 같다. 경계에서만 쓰고 Domain 타입에 담지 않는다.
public struct UnitRect: Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}
