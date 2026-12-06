import Foundation

public struct AspectRatio: Codable, Sendable, Hashable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        precondition(width > 0 && height > 0)
        self.width = width
        self.height = height
    }

    public static let portrait9x16 = AspectRatio(width: 9, height: 16)
    public static let landscape16x9 = AspectRatio(width: 16, height: 9)
    public static let square = AspectRatio(width: 1, height: 1)
    public static let portrait4x5 = AspectRatio(width: 4, height: 5)

    /// 가로 / 세로.
    public var value: Double { Double(width) / Double(height) }

    /// 이 비율로 `sourceSize` 안에 들어가는 가장 큰 크기.
    public func largestSize(fitting sourceSize: PixelSize) -> PixelSize {
        let width = min(sourceSize.width, sourceSize.height * value)
        return PixelSize(width: width, height: width / value)
    }

    /// 긴 변이 `longSide` 이하이고 가로세로가 짝수인 출력 크기.
    public func outputSize(longSide: Int) -> PixelSize {
        let scale = Double(longSide) / Double(max(width, height))
        func even(_ value: Double) -> Double { max(2, (value / 2).rounded(.down) * 2) }
        return PixelSize(width: even(Double(width) * scale), height: even(Double(height) * scale))
    }
}

/// 추적 실패 구간에서 가상 카메라가 움직이는 방식.
public enum FailurePolicy: String, Codable, Sendable {
    /// 마지막 크롭 위치에 멈춘다.
    case holdLast
}

/// 인물의 어느 부분을 화면에 담을지. 인물에 맞춰 자를 때(`personMargin`이 있을 때)만 쓴다.
///
/// 포즈를 검출하지 않고 인물 박스의 위쪽 일부를 쓴다. 서 있는 사람을 기준으로 잡은 비율이라
/// 앉거나 누운 자세에서는 맞지 않는다.
public enum FramingMode: String, Codable, Sendable, CaseIterable {
    case fullBody, upperBody, closeUp

    /// 인물 박스의 위에서부터 쓰는 높이의 비율.
    public var heightFraction: Double {
        switch self {
        case .fullBody: 1
        case .upperBody: 0.55
        case .closeUp: 0.3
        }
    }

    /// 이 모드에서 화면에 담을 영역. 박스의 위쪽 일부다.
    public func region(of box: PixelRect) -> PixelRect {
        PixelRect(x: box.x, y: box.y, width: box.width, height: box.height * heightFraction)
    }
}

public struct ReframingConfiguration: Codable, Sendable, Hashable {
    public var aspectRatio: AspectRatio
    /// 확대 수준. 1이면 원본 안에 들어가는 가장 큰 크롭이다.
    public var zoom: Double
    /// EMA의 시간 상수(초). 0이면 안정화하지 않는다.
    public var smoothingTimeConstant: Double
    /// 박스 안에서 카메라가 향할 지점의 세로 위치. 0이 위, 1이 아래다.
    public var verticalAnchor: Double
    public var failurePolicy: FailurePolicy
    /// nil이 아니면 크롭 크기를 인물 크기에 맞춘다. 값은 인물 박스의 위아래(또는 좌우)에 두는 여백의 비율이다.
    /// 0.1이면 박스 높이의 10%씩을 위와 아래에 둔다. 이때 `zoom`과 `verticalAnchor`는 쓰지 않고 인물을 가운데 둔다.
    public var personMargin: Double?
    /// 대상이 화면 가운데에서 이만큼 벗어날 때까지는 카메라를 움직이지 않는다. 크롭 크기에 대한 비율이며 0이면 쓰지 않는다.
    /// 0.1이면 가운데에서 좌우로 크롭 너비의 10%, 위아래로 크롭 높이의 10%까지는 가만히 있는다.
    public var deadZone: Double
    /// 카메라가 1초에 움직일 수 있는 최대 거리. 크롭 높이에 대한 비율이며 nil이면 제한하지 않는다.
    public var maximumPanSpeed: Double?
    /// 크롭 크기가 1초에 바뀔 수 있는 최대 비율. 0.5면 1초에 약 1.65배(e^0.5)까지 커지거나 작아진다. nil이면 제한하지 않는다.
    public var maximumZoomSpeed: Double?
    /// 인물의 어느 부분을 담을지.
    public var framing: FramingMode = .fullBody
    /// 참이면 뒤의 위치까지 보고 안정화해 지연을 없앤다(Look-ahead). 거짓이면 지난 위치만 보는 EMA다.
    public var usesLookAhead = true

    public init(
        aspectRatio: AspectRatio = .portrait9x16, zoom: Double = 1, smoothingTimeConstant: Double = 0.5,
        verticalAnchor: Double = 0.4, failurePolicy: FailurePolicy = .holdLast, personMargin: Double? = nil,
        deadZone: Double = 0, maximumPanSpeed: Double? = nil, maximumZoomSpeed: Double? = nil
    ) {
        self.deadZone = min(max(0, deadZone), 0.45)
        self.maximumPanSpeed = maximumPanSpeed.map { max(0.01, $0) }
        self.maximumZoomSpeed = maximumZoomSpeed.map { max(0.01, $0) }
        self.personMargin = personMargin.map { max(0, $0) }
        self.aspectRatio = aspectRatio
        self.zoom = max(1, zoom)
        self.smoothingTimeConstant = max(0, smoothingTimeConstant)
        self.verticalAnchor = min(max(0, verticalAnchor), 1)
        self.failurePolicy = failurePolicy
    }
}

extension ReframingConfiguration {
    private enum CodingKeys: String, CodingKey {
        case aspectRatio, zoom, smoothingTimeConstant, verticalAnchor, failurePolicy, personMargin
        case deadZone, maximumPanSpeed, maximumZoomSpeed, framing, usesLookAhead
    }

    /// 이전 버전이 저장한 설정에는 뒤에 더한 항목이 없다. 없는 항목은 기본값으로 읽는다.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            aspectRatio: try container.decode(AspectRatio.self, forKey: .aspectRatio),
            zoom: try container.decode(Double.self, forKey: .zoom),
            smoothingTimeConstant: try container.decode(Double.self, forKey: .smoothingTimeConstant),
            verticalAnchor: try container.decode(Double.self, forKey: .verticalAnchor),
            failurePolicy: try container.decode(FailurePolicy.self, forKey: .failurePolicy),
            personMargin: try container.decodeIfPresent(Double.self, forKey: .personMargin),
            deadZone: try container.decodeIfPresent(Double.self, forKey: .deadZone) ?? 0,
            maximumPanSpeed: try container.decodeIfPresent(Double.self, forKey: .maximumPanSpeed),
            maximumZoomSpeed: try container.decodeIfPresent(Double.self, forKey: .maximumZoomSpeed))
        framing = try container.decodeIfPresent(FramingMode.self, forKey: .framing) ?? .fullBody
        usesLookAhead = try container.decodeIfPresent(Bool.self, forKey: .usesLookAhead) ?? true
    }
}

public struct CropKeyframe: Codable, Sendable, Equatable {
    public var timestamp: VideoTimestamp
    /// Source 좌표. 항상 원본 경계 안에 있다.
    public var region: PixelRect

    public init(timestamp: VideoTimestamp, region: PixelRect) {
        self.timestamp = timestamp
        self.region = region
    }
}

/// 가상 카메라가 보는 영역의 시간별 경로.
///
/// 미리보기와 내보내기는 `region(at:)` 하나로만 크롭 영역을 조회한다.
public struct CropPath: Codable, Sendable, Equatable {
    public var sourceSize: PixelSize
    /// 시간순.
    public var keyframes: [CropKeyframe]

    public init(sourceSize: PixelSize, keyframes: [CropKeyframe]) {
        self.sourceSize = sourceSize
        self.keyframes = keyframes
    }

    /// `time`의 크롭 영역. 키프레임 사이는 선형 보간하고, 범위 밖은 가장 가까운 키프레임을 쓴다.
    /// 키프레임이 없으면 nil이다.
    public func region(at time: VideoTimestamp) -> PixelRect? {
        guard let first = keyframes.first, let last = keyframes.last else { return nil }
        if time <= first.timestamp { return first.region }
        if time >= last.timestamp { return last.region }

        // time보다 뒤에 있는 첫 키프레임을 이진 탐색으로 찾는다.
        var low = 0
        var high = keyframes.count - 1
        while low < high {
            let mid = (low + high) / 2
            if keyframes[mid].timestamp <= time { low = mid + 1 } else { high = mid }
        }
        let after = keyframes[low]
        let before = keyframes[low - 1]
        let span = after.timestamp.seconds(since: before.timestamp)
        guard span > 0 else { return after.region }
        return before.region.interpolated(to: after.region, t: time.seconds(since: before.timestamp) / span)
    }
}

/// 시각이 붙은 점. 안정화의 입력과 출력이다.
public struct TimedPoint: Sendable, Equatable {
    public var timestamp: VideoTimestamp
    public var point: PixelPoint

    public init(timestamp: VideoTimestamp, point: PixelPoint) {
        self.timestamp = timestamp
        self.point = point
    }
}

extension ReframingConfiguration {
    /// 인물 박스를 여백과 함께 담는 가장 작은 크롭의 높이. `personMargin`이 nil이면 nil이다.
    ///
    /// 박스가 화면 비율보다 옆으로 넓으면(팔을 벌린 자세) 너비가 다 들어가도록 높이를 키운다.
    /// 원본에 들어가는 가장 큰 크롭보다 커지지는 않는다.
    public func fittedCropHeight(for box: PixelRect, sourceSize: PixelSize) -> Double? {
        guard let personMargin else { return nil }
        let box = framing.region(of: box)
        let needed = max(box.height, box.width / aspectRatio.value) * (1 + 2 * personMargin)
        return min(max(needed, 16), aspectRatio.largestSize(fitting: sourceSize).height)
    }

    /// 안정화하지 않은, 이 박스 하나만 본 크롭 영역. 추적이 진행되는 동안의 미리보기에 쓴다.
    public func region(around box: PixelRect, sourceSize: PixelSize) -> PixelRect {
        let largest = aspectRatio.largestSize(fitting: sourceSize)
        let height = fittedCropHeight(for: box, sourceSize: sourceSize) ?? largest.height / zoom
        let width = height * aspectRatio.value
        let centerY = personMargin == nil ? box.y + box.height * verticalAnchor : framing.region(of: box).midY
        return PixelRect(x: box.midX - width / 2, y: centerY - height / 2, width: width, height: height).moved(inside: sourceSize)
    }
}
