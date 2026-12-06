import Foundation

/// 추적 경로와 설정으로 크롭 경로를 만든다. 영상 프레임을 보지 않는 순수 계산이다.
///
/// 단계는 Documentation/reframing-strategy.md와 같다.
/// 1. 목표 지점 계산  2. 실패 구간 채우기  3. 안정화  4. 크롭 크기 결정  5. 경계 안으로 밀어 넣기
public struct DefaultCropPathGenerator<Smoother: TrajectorySmoother>: CropPathGenerator {
    public var smoother: Smoother
    /// 사용자가 화면을 직접 정한 시각(수동 박스). 이 시각의 위치와 크기는 안정화로 바꾸지 않는다.
    ///
    /// 정하지 않으면 추적 구간 한가운데의 수동 박스는 앞뒤 위치와 평균되어, 옮긴 화면이 절반쯤 되돌아간다.
    public var keyTimestamps: Set<VideoTimestamp>

    public init(smoother: Smoother, keyTimestamps: Set<VideoTimestamp> = []) {
        self.smoother = smoother
        self.keyTimestamps = keyTimestamps
    }

    public func makeCropPath(
        from trajectory: TrackingTrajectory, sourceSize: PixelSize, configuration: ReframingConfiguration
    ) -> CropPath {
        // 1. 박스마다 카메라가 향할 지점을 구한다. 인물에 맞추는 방식이면 박스의 한가운데다.
        let fitsPerson = configuration.personMargin != nil
        var targets = trajectory.observations.map { observation in
            TimedPoint(
                timestamp: observation.timestamp,
                point: PixelPoint(
                    x: observation.boundingBox.midX,
                    y: fitsPerson
                        ? configuration.framing.region(of: observation.boundingBox).midY
                        : observation.boundingBox.y + observation.boundingBox.height * configuration.verticalAnchor
                )
            )
        }
        guard !targets.isEmpty else { return CropPath(sourceSize: sourceSize, keyframes: []) }
        // 인물에 맞추는 방식에서 박스마다 필요한 크롭 높이. 위치와 같은 방법으로 채우고 안정화하려고 점의 x에 담는다.
        var heights = trajectory.observations.compactMap { observation in
            configuration.fittedCropHeight(for: observation.boundingBox, sourceSize: sourceSize).map {
                TimedPoint(timestamp: observation.timestamp, point: PixelPoint(x: $0, y: 0))
            }
        }

        // 1-1. Dead Zone. 대상이 가운데 근처에서 조금 움직이는 동안에는 목표 지점을 그대로 둔다.
        let largestCrop = configuration.aspectRatio.largestSize(fitting: sourceSize)
        if configuration.deadZone > 0 {
            let rawHeights = heights.count == targets.count ? heights.map(\.point.x) : nil
            let centered = targets
            targets = Self.applyingDeadZone(targets, fraction: configuration.deadZone) { index in
                let height = rawHeights?[index] ?? largestCrop.height / configuration.zoom
                return PixelSize(width: height * configuration.aspectRatio.value, height: height)
            }
            // 사용자가 정한 화면에는 Dead Zone을 걸지 않는다. 정한 자리가 그대로 화면 가운데에 와야 한다.
            for index in targets.indices where keyTimestamps.contains(targets[index].timestamp) {
                targets[index] = centered[index]
            }
        }

        // 2. 실패 구간을 정책에 따라 채운다.
        switch configuration.failurePolicy {
        case .holdLast:
            targets = Self.holdingLastPosition(targets, during: trajectory.failures)
            heights = Self.holdingLastPosition(heights, during: trajectory.failures)
        }

        // 3. 흔들림을 줄인다.
        // 한쪽으로만 지나면 빠르게 움직이는 대상에 뒤처진다. 경로 전체를 알고 있으므로 거꾸로 한 번 더 지나 지연을 없앤다.
        // 두 번 지나면 더 많이 뭉개지므로 한 번의 시간 상수를 줄여 전체 강도를 비슷하게 맞춘다.
        var passConfiguration = configuration
        if configuration.usesLookAhead {
            passConfiguration.smoothingTimeConstant = configuration.smoothingTimeConstant / 2.0.squareRoot()
        }
        var smoothed = smoothedWithoutLag(targets, configuration: passConfiguration, failures: trajectory.failures)

        // 4. 크롭 크기를 정한다. 고정 방식이면 영상 전체에서 같고, 인물에 맞추는 방식이면 인물 크기를 따라간다.
        let largest = configuration.aspectRatio.largestSize(fitting: sourceSize)
        let fixedSize = PixelSize(width: largest.width / configuration.zoom, height: largest.height / configuration.zoom)
        // 크기는 위치보다 천천히 바꾼다. 팔을 뻗을 때마다 화면이 커졌다 작아지면 보기 불편하다.
        var sizeConfiguration = configuration
        sizeConfiguration.smoothingTimeConstant = passConfiguration.smoothingTimeConstant * 3
        var smoothedHeights = smoothedWithoutLag(heights, configuration: sizeConfiguration, failures: trajectory.failures)

        // 4-1. 속도 제한. 안정화한 뒤에 걸어야 제한이 실제 화면의 움직임에 그대로 적용된다.
        if let speed = configuration.maximumZoomSpeed {
            smoothedHeights = Self.limitingZoomSpeed(smoothedHeights, maximum: speed)
        }
        if let speed = configuration.maximumPanSpeed {
            let sizes = smoothedHeights.count == smoothed.count ? smoothedHeights.map(\.point.x) : nil
            smoothed = Self.limitingPanSpeed(smoothed, maximum: speed) { sizes?[$0] ?? fixedSize.height }
        }

        // 5. 목표 지점을 가운데 두고, 원본을 벗어나면 안쪽으로 옮긴다. 이 뒤로는 아무 연산도 하지 않는다.
        let keyframes = smoothed.enumerated().map { index, target in
            let cropSize = smoothedHeights.count == smoothed.count
                ? PixelSize(width: smoothedHeights[index].point.x * configuration.aspectRatio.value, height: smoothedHeights[index].point.x)
                : fixedSize
            return CropKeyframe(
                timestamp: target.timestamp,
                region: PixelRect(
                    x: target.point.x - cropSize.width / 2,
                    y: target.point.y - cropSize.height / 2,
                    width: cropSize.width,
                    height: cropSize.height
                ).moved(inside: sourceSize)
            )
        }
        return CropPath(sourceSize: sourceSize, keyframes: keyframes)
    }

    /// 목표 지점이 카메라 중심에서 `fraction × 크롭 크기` 안에 있는 동안에는 카메라 중심을 그대로 둔다.
    /// 벗어나면 벗어난 만큼만 따라간다.
    static func applyingDeadZone(_ points: [TimedPoint], fraction: Double, cropSize: (Int) -> PixelSize) -> [TimedPoint] {
        guard fraction > 0, var camera = points.first?.point else { return points }
        func follow(_ camera: Double, _ target: Double, _ radius: Double) -> Double {
            if target > camera + radius { return target - radius }
            if target < camera - radius { return target + radius }
            return camera
        }
        return points.enumerated().map { index, point in
            let size = cropSize(index)
            camera = PixelPoint(
                x: follow(camera.x, point.point.x, size.width * fraction),
                y: follow(camera.y, point.point.y, size.height * fraction))
            return TimedPoint(timestamp: point.timestamp, point: camera)
        }
    }

    /// 한 점에서 다음 점까지 움직이는 거리를 `maximum × 크롭 높이 × 경과 시간` 이하로 줄인다.
    static func limitingPanSpeed(_ points: [TimedPoint], maximum: Double, cropHeight: (Int) -> Double) -> [TimedPoint] {
        guard var previous = points.first else { return points }
        var result = [previous]
        for (index, point) in points.enumerated().dropFirst() {
            let limit = maximum * cropHeight(index) * max(0, point.timestamp.seconds(since: previous.timestamp))
            let dx = point.point.x - previous.point.x, dy = point.point.y - previous.point.y
            let distance = (dx * dx + dy * dy).squareRoot()
            let scale = distance > limit && distance > 0 ? limit / distance : 1
            previous = TimedPoint(timestamp: point.timestamp, point: PixelPoint(x: previous.point.x + dx * scale, y: previous.point.y + dy * scale))
            result.append(previous)
        }
        return result
    }

    /// 크롭 높이(점의 x)가 1초에 `e^maximum`배보다 빨리 바뀌지 않게 한다.
    static func limitingZoomSpeed(_ heights: [TimedPoint], maximum: Double) -> [TimedPoint] {
        guard var previous = heights.first else { return heights }
        var result = [previous]
        for point in heights.dropFirst() {
            let factor = exp(maximum * max(0, point.timestamp.seconds(since: previous.timestamp)))
            let value = min(max(point.point.x, previous.point.x / factor), previous.point.x * factor)
            previous = TimedPoint(timestamp: point.timestamp, point: PixelPoint(x: value, y: 0))
            result.append(previous)
        }
        return result
    }

    /// 지연 없이 안정화한다. 실패 구간이 시작하는 곳에서 경로를 토막으로 나누고 토막마다 양방향으로 지난다.
    ///
    /// 토막을 나누는 이유: 실패 구간에서는 마지막으로 본 위치에 정확히 멈춰야 한다. 토막의 첫 점(실패 구간의 시작)은
    /// 안정화하기 전의 위치에서 출발하고, 앞 토막의 끝도 같은 위치로 끝나므로 둘이 끊기지 않고 이어진다.
    func smoothedWithoutLag(_ points: [TimedPoint], configuration: ReframingConfiguration, failures: [TrackingFailure]) -> [TimedPoint] {
        var result: [TimedPoint] = []
        result.reserveCapacity(points.count)
        var chunkStart = 0
        for index in points.indices.dropFirst() where points[index - 1].timestamp < points[index].timestamp
            && failures.contains(where: { $0.span.start == points[index].timestamp }) {
            result += smoothedChunk(Array(points[chunkStart..<index]), configuration: configuration, failures: failures)
            chunkStart = index
        }
        result += smoothedChunk(Array(points[chunkStart...]), configuration: configuration, failures: failures)
        return result
    }

    private func smoothedChunk(_ raw: [TimedPoint], configuration: ReframingConfiguration, failures: [TrackingFailure]) -> [TimedPoint] {
        // Look-ahead를 끄면 지난 위치만 보는 안정화 한 번으로 끝낸다. 대상이 빠르게 움직이면 화면이 뒤처진다.
        let smoothed = configuration.usesLookAhead
            ? Self.removingLag(
                smoother.smooth(raw, configuration: configuration), raw: raw,
                timeConstant: configuration.smoothingTimeConstant, failures: failures)
            : smoother.smooth(raw, configuration: configuration)
        return Self.pinning(smoothed, to: raw, at: keyTimestamps, timeConstant: configuration.smoothingTimeConstant, failures: failures)
    }

    /// 사용자가 정한 시각의 점을 안정화하기 전의 위치로 되돌리고, 그 차이를 앞뒤 점에 부드럽게 나눠 더한다.
    ///
    /// 정한 점에서는 차이를 모두 더하고, 멀어질수록 `tau`의 시간 상수로 줄인다. 정한 점이 둘이면 그 사이에서는
    /// 한쪽의 몫이 다른 쪽 점에서 0이 되게 해, 두 점 모두 정확히 제자리에 오고 그 사이가 끊기지 않는다.
    /// 실패 구간 안의 점은 건드리지 않는다.
    static func pinning(
        _ points: [TimedPoint], to raw: [TimedPoint], at keyTimestamps: Set<VideoTimestamp>, timeConstant tau: Double,
        failures: [TrackingFailure]
    ) -> [TimedPoint] {
        guard !keyTimestamps.isEmpty, points.count == raw.count else { return points }
        let keys = points.indices.filter { keyTimestamps.contains(points[$0].timestamp) }
        guard !keys.isEmpty else { return points }
        let scale = max(tau, 0.001)
        let isHeld = { (point: TimedPoint) in failures.contains { $0.span.start <= point.timestamp && point.timestamp <= $0.span.end } }
        let error = { (index: Int) in
            PixelPoint(x: raw[index].point.x - points[index].point.x, y: raw[index].point.y - points[index].point.y)
        }
        /// `from`에서 1, 멀어질수록 줄고, `zeroAt`(있으면)에서 0이 되는 몫.
        func weight(at index: Int, from key: Int, zeroAt other: Int?) -> Double {
            let value = exp(-abs(points[index].timestamp.seconds(since: points[key].timestamp)) / scale)
            guard let other else { return value }
            let floor = exp(-abs(points[other].timestamp.seconds(since: points[key].timestamp)) / scale)
            return floor < 1 ? max(0, (value - floor) / (1 - floor)) : 0
        }
        var result = points
        for index in points.indices {
            if keyTimestamps.contains(points[index].timestamp) {
                result[index] = raw[index]
                continue
            }
            if isHeld(points[index]) { continue }
            let before = keys.last { $0 < index }, after = keys.first { $0 > index }
            var dx = 0.0, dy = 0.0
            if let before {
                let share = weight(at: index, from: before, zeroAt: after)
                dx += error(before).x * share
                dy += error(before).y * share
            }
            if let after {
                let share = weight(at: index, from: after, zeroAt: before)
                dx += error(after).x * share
                dy += error(after).y * share
            }
            result[index].point = PixelPoint(x: points[index].point.x + dx, y: points[index].point.y + dy)
        }
        return result
    }

    /// 앞에서 뒤로 안정화한 점들을 뒤에서 앞으로 한 번 더 지나, 한쪽으로만 지날 때 생긴 지연을 없앤다.
    ///
    /// 맨 끝 점은 안정화하기 전의 위치에서 출발한다. 그래야 경로의 끝(마지막으로 지정한 화면)이 지연 없이 제자리에 온다.
    /// 실패 구간 안의 점은 건드리지 않는다. 대상이 보이지 않는 동안 카메라가 다음 위치를 향해 미리 움직이면 안 된다.
    static func removingLag(
        _ points: [TimedPoint], raw: [TimedPoint], timeConstant tau: Double, failures: [TrackingFailure]
    ) -> [TimedPoint] {
        guard tau > 0, points.count == raw.count, var next = raw.last else { return points }
        let isHeld = { (point: TimedPoint) in failures.contains { $0.span.start <= point.timestamp && point.timestamp <= $0.span.end } }
        var result = points
        if !isHeld(next) { result[result.count - 1] = next } else { next = points[points.count - 1] }
        for index in points.indices.dropLast().reversed() {
            let current = points[index]
            if !isHeld(current) {
                let alpha = 1 - exp(-abs(next.timestamp.seconds(since: current.timestamp)) / tau)
                result[index].point = PixelPoint(
                    x: next.point.x + alpha * (current.point.x - next.point.x),
                    y: next.point.y + alpha * (current.point.y - next.point.y))
            }
            next = result[index]
        }
        return result
    }

    /// 실패 구간의 시작과 끝에 직전 위치를 넣는다.
    ///
    /// 이 점들이 없으면 실패 구간의 앞뒤 위치가 직선으로 이어져, 대상이 보이지 않는 동안에도
    /// 카메라가 움직인다. 실패 구간이 맨 앞에 있으면 그 뒤의 첫 위치를 쓴다.
    static func holdingLastPosition(_ targets: [TimedPoint], during failures: [TrackingFailure]) -> [TimedPoint] {
        guard !failures.isEmpty else { return targets }
        // (점, 채워 넣은 점인지)
        var result = targets.map { (point: $0, isHeld: false) }
        for failure in failures {
            let held = targets.last { $0.timestamp < failure.span.start } ?? targets.first { $0.timestamp >= failure.span.end }
            guard let held else { continue }
            result.append((TimedPoint(timestamp: failure.span.start, point: held.point), true))
            result.append((TimedPoint(timestamp: failure.span.end, point: held.point), true))
        }
        // 같은 시각이면 채워 넣은 점이 먼저 온다. 그래야 실패 구간이 끝나는 시각의 관측이
        // 구간 끝의 고정 위치를 덮어쓰지 않고, 안정화가 그 위치에서 출발해 따라간다.
        return result.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.point.timestamp != rhs.element.point.timestamp {
                    return lhs.element.point.timestamp < rhs.element.point.timestamp
                }
                if lhs.element.isHeld != rhs.element.isHeld { return lhs.element.isHeld }
                return lhs.offset < rhs.offset
            }
            .map(\.element.point)
    }
}

extension DefaultCropPathGenerator where Smoother == EMASmoother {
    public init(keyTimestamps: Set<VideoTimestamp> = []) {
        self.init(smoother: EMASmoother(), keyTimestamps: keyTimestamps)
    }
}
