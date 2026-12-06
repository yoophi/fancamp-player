import Foundation
import Testing
@testable import FanCamCore

private let hd = PixelSize(width: 1920, height: 1080)
private func time(_ seconds: Double) -> VideoTimestamp { VideoTimestamp(seconds: seconds, timescale: 30000) }

/// 가로로 움직이는 인물의 합성 추적 경로. `x`는 박스 중심의 가로 위치다.
private func trajectory(_ samples: [(t: Double, x: Double)], failures: [TrackingFailure] = []) -> TrackingTrajectory {
    let observations = samples.map { sample in
        TrackingObservation(
            timestamp: time(sample.t),
            boundingBox: PixelRect(x: sample.x - 100, y: 300, width: 200, height: 600), confidence: 1)
    }
    return TrackingTrajectory(
        target: TrackingTarget(trackID: 0, selectedAt: time(samples[0].t), initialBox: observations[0].boundingBox),
        observations: observations, failures: failures)
}

@Suite struct AspectRatioTests {
    @Test func largestPortraitCropInLandscapeVideoUsesFullHeight() {
        let size = AspectRatio.portrait9x16.largestSize(fitting: hd)
        #expect(size == PixelSize(width: 607.5, height: 1080))
    }

    @Test func largestLandscapeCropInPortraitVideoUsesFullWidth() {
        let size = AspectRatio.landscape16x9.largestSize(fitting: PixelSize(width: 1080, height: 1920))
        #expect(size == PixelSize(width: 1080, height: 607.5))
    }

    @Test func sameRatioUsesWholeFrame() {
        #expect(AspectRatio.landscape16x9.largestSize(fitting: hd) == hd)
    }

    @Test(arguments: [AspectRatio.portrait9x16, .landscape16x9, .square, .portrait4x5, AspectRatio(width: 3, height: 7)])
    func outputSizeIsEvenAndWithinLongSide(ratio: AspectRatio) {
        let size = ratio.outputSize(longSide: 1920)
        #expect(size.width.truncatingRemainder(dividingBy: 2) == 0)
        #expect(size.height.truncatingRemainder(dividingBy: 2) == 0)
        #expect(max(size.width, size.height) <= 1920)
        #expect(abs(size.width / size.height - ratio.value) < 0.01)
    }

    @Test func portraitOutputIs1080x1920() {
        #expect(AspectRatio.portrait9x16.outputSize(longSide: 1920) == PixelSize(width: 1080, height: 1920))
    }
}

@Suite struct CropPathGeneratorTests {
    let generator = DefaultCropPathGenerator()

    @Test func everyRegionStaysInsideSourceWithExactAspectRatio() {
        // 화면 왼쪽 끝에서 오른쪽 끝까지, 경계를 넘는 위치까지 움직인다.
        let samples = stride(from: 0.0, through: 10.0, by: 1.0 / 30).map { (t: $0, x: -200 + $0 * 240) }
        for zoom in [1.0, 1.5, 3.0] {
            let path = generator.makeCropPath(
                from: trajectory(samples), sourceSize: hd, configuration: ReframingConfiguration(zoom: zoom))
            #expect(path.keyframes.count == samples.count)
            for keyframe in path.keyframes {
                let region = keyframe.region
                #expect(region.x >= 0 && region.y >= 0)
                #expect(region.maxX <= hd.width + 1e-9 && region.maxY <= hd.height + 1e-9)
                #expect(abs(region.width / region.height - 9.0 / 16.0) < 1e-12)
                #expect(abs(region.width - 607.5 / zoom) < 1e-9)
            }
        }
    }

    @Test func stationarySubjectIsCentered() throws {
        let path = generator.makeCropPath(
            from: trajectory([(0, 960), (1, 960), (2, 960)]), sourceSize: hd, configuration: ReframingConfiguration())
        let region = try #require(path.keyframes.last?.region)
        #expect(abs(region.midX - 960) < 1e-9)
    }

    @Test func verticalAnchorMovesCropTowardHead() throws {
        // 줌을 걸어야 세로로 움직일 여유가 생긴다. 박스는 y 300~900이다.
        func midY(anchor: Double) throws -> Double {
            let path = generator.makeCropPath(
                from: trajectory([(0, 960)]), sourceSize: hd,
                configuration: ReframingConfiguration(zoom: 2, verticalAnchor: anchor))
            return try #require(path.keyframes.first?.region.midY)
        }
        #expect(try midY(anchor: 0.25) == 450)
        #expect(try midY(anchor: 0.5) == 600)
    }

    @Test func holdsLastPositionDuringFailure() throws {
        // 1~3초 사이에 대상을 잃었고, 돌아왔을 때는 멀리 떨어진 곳에 있다.
        let failure = TrackingFailure(span: TimeSpan(start: time(1), end: time(3)), reason: .lost)
        let path = generator.makeCropPath(
            from: trajectory([(0, 600), (0.5, 600), (1 - 1.0 / 30, 600), (3, 1400), (4, 1400)], failures: [failure]),
            sourceSize: hd, configuration: ReframingConfiguration(smoothingTimeConstant: 0.2))
        let before = try #require(path.region(at: time(0.9)))
        for t in [1.0, 1.5, 2.0, 2.9] {
            let during = try #require(path.region(at: time(t)))
            #expect(abs(during.x - before.x) < 1e-6, "실패 구간(\(t)초)에서 카메라가 움직였다")
        }
        // 돌아온 뒤에는 순간 이동하지 않고 따라간다.
        let justAfter = try #require(path.region(at: time(3)))
        #expect(abs(justAfter.x - before.x) < 1e-6)
        let later = try #require(path.region(at: time(4)))
        #expect(later.x > before.x + 100)
    }

    @Test func followsFastMotionWithoutLag() throws {
        // 초당 800픽셀로 움직이는 대상. 한쪽으로만 안정화하면 수백 픽셀 뒤처진다.
        let samples = stride(from: 0.0, through: 3.0, by: 0.1).map { (t: $0, x: 600 + 800 * $0) }
        let path = generator.makeCropPath(
            from: trajectory(samples), sourceSize: PixelSize(width: 3840, height: 2160),
            configuration: ReframingConfiguration(smoothingTimeConstant: 0.5))
        let middle = try #require(path.region(at: time(1.5)))
        #expect(abs(middle.midX - (600 + 800 * 1.5)) < 20)
    }

    @Test func deadZoneIgnoresSmallMovement() throws {
        // 대상이 가운데에서 ±40픽셀 흔들린다. 9:16 크롭의 너비는 607.5이고 Dead Zone 10%는 약 61픽셀이다.
        var samples: [(t: Double, x: Double)] = []
        for index in 0...30 { samples.append((t: Double(index) * 0.1, x: index % 2 == 0 ? 1000.0 : 920.0)) }
        func travel(_ deadZone: Double) -> Double {
            let path = generator.makeCropPath(
                from: trajectory(samples), sourceSize: hd, configuration: ReframingConfiguration(smoothingTimeConstant: 0, deadZone: deadZone))
            var total = 0.0
            for (before, after) in zip(path.keyframes, path.keyframes.dropFirst()) { total += abs(after.region.midX - before.region.midX) }
            return total
        }
        #expect(travel(0) > 1000)
        // 처음 한 번만 Dead Zone 안으로 들어오도록 움직이고(80 - 60.75픽셀), 그 뒤로는 가만히 있는다.
        #expect(abs(travel(0.1) - 19.25) < 1e-6)
    }

    @Test func deadZoneFollowsWhenTargetLeavesIt() throws {
        let path = generator.makeCropPath(
            from: trajectory([(0, 600), (1, 600), (2, 1000)]), sourceSize: hd,
            configuration: ReframingConfiguration(smoothingTimeConstant: 0, deadZone: 0.1))
        // 400픽셀 움직였고 Dead Zone 반경은 60.75픽셀이므로 카메라는 그만큼 덜 간다.
        let last = try #require(path.keyframes.last?.region.midX)
        #expect(abs(last - (1000 - 60.75)) < 1e-6)
    }

    @Test func panSpeedIsLimited() throws {
        // 1초 만에 600픽셀을 건너뛴다. 크롭 높이는 1080이고 제한은 초당 0.2배(216픽셀)다.
        let samples: [(t: Double, x: Double)] = stride(from: 0.0, through: 4.0, by: 0.1).map { (second: Double) in (t: second, x: second < 1 ? 600.0 : 1200.0) }
        let path = generator.makeCropPath(
            from: trajectory(samples), sourceSize: hd, configuration: ReframingConfiguration(smoothingTimeConstant: 0, maximumPanSpeed: 0.2))
        for (before, after) in zip(path.keyframes, path.keyframes.dropFirst()) {
            let speed = abs(after.region.midX - before.region.midX) / after.timestamp.seconds(since: before.timestamp)
            #expect(speed <= 216 + 1e-6)
        }
        #expect(abs(try #require(path.keyframes.last?.region.midX) - 1200) < 1e-6)
    }

    @Test func zoomSpeedIsLimited() throws {
        // 인물 박스의 높이가 갑자기 두 배가 된다.
        let observations = stride(from: 0.0, through: 3.0, by: 0.1).map { second in
            TrackingObservation(
                timestamp: time(second),
                boundingBox: PixelRect(x: 1800, y: 600, width: 200, height: second < 1 ? 400 : 800), confidence: 1)
        }
        let source = PixelSize(width: 3840, height: 2160)
        let path = generator.makeCropPath(
            from: TrackingTrajectory(
                target: TrackingTarget(trackID: 0, selectedAt: time(0), initialBox: observations[0].boundingBox), observations: observations),
            sourceSize: source, configuration: ReframingConfiguration(smoothingTimeConstant: 0, personMargin: 0.1, maximumZoomSpeed: 0.3))
        for (before, after) in zip(path.keyframes, path.keyframes.dropFirst()) {
            let ratio = after.region.height / before.region.height
            #expect(ratio <= exp(0.3 * after.timestamp.seconds(since: before.timestamp)) + 1e-9)
        }
        #expect(try #require(path.keyframes.last?.region.height) > 900)
    }

    @Test func decodesConfigurationSavedBeforeNewSettings() throws {
        let json = #"{"aspectRatio":{"width":9,"height":16},"zoom":1,"smoothingTimeConstant":0.5,"verticalAnchor":0.4,"failurePolicy":"holdLast","personMargin":0.1}"#
        let decoded = try JSONDecoder().decode(ReframingConfiguration.self, from: Data(json.utf8))
        #expect(decoded == ReframingConfiguration(personMargin: 0.1))
        let full = ReframingConfiguration(deadZone: 0.1, maximumPanSpeed: 1, maximumZoomSpeed: 0.5)
        #expect(try JSONDecoder().decode(ReframingConfiguration.self, from: JSONEncoder().encode(full)) == full)
    }

    @Test func failureAtStartHoldsFirstKnownPosition() throws {
        let failure = TrackingFailure(span: TimeSpan(start: time(0), end: time(2)), reason: .lost)
        let path = generator.makeCropPath(
            from: trajectory([(2, 900), (3, 900)], failures: [failure]), sourceSize: hd, configuration: ReframingConfiguration())
        let atStart = try #require(path.region(at: time(0)))
        #expect(abs(atStart.midX - 900) < 1e-6)
    }

    @Test func emptyTrajectoryGivesEmptyPath() {
        let empty = TrackingTrajectory(target: TrackingTarget(trackID: 0, selectedAt: .zero, initialBox: PixelRect(x: 0, y: 0, width: 1, height: 1)))
        let path = generator.makeCropPath(from: empty, sourceSize: hd, configuration: ReframingConfiguration())
        #expect(path.keyframes.isEmpty)
        #expect(path.region(at: .zero) == nil)
    }
}

@Suite struct CropPathLookupTests {
    let path = CropPath(sourceSize: hd, keyframes: [
        CropKeyframe(timestamp: time(1), region: PixelRect(x: 0, y: 0, width: 600, height: 1080)),
        CropKeyframe(timestamp: time(2), region: PixelRect(x: 100, y: 0, width: 600, height: 1080)),
        CropKeyframe(timestamp: time(4), region: PixelRect(x: 500, y: 0, width: 600, height: 1080)),
    ])

    @Test func interpolatesLinearlyBetweenKeyframes() {
        #expect(path.region(at: time(1.5))?.x == 50)
        #expect(path.region(at: time(3))?.x == 300)
        #expect(path.region(at: time(2))?.x == 100)
    }

    @Test func clampsOutsideRange() {
        #expect(path.region(at: time(0))?.x == 0)
        #expect(path.region(at: time(10))?.x == 500)
    }
}

@Suite struct EMASmootherTests {
    let smoother = EMASmoother()

    private func step(at times: [Double]) -> [TimedPoint] {
        // 0초에 0에 있다가 그 뒤로 계속 100에 있는 계단 입력.
        times.map { TimedPoint(timestamp: time($0), point: PixelPoint(x: $0 == 0 ? 0 : 100, y: 0)) }
    }

    @Test func zeroTimeConstantLeavesPointsUnchanged() {
        let points = step(at: [0, 0.1, 0.2])
        #expect(smoother.smooth(points, configuration: ReframingConfiguration(smoothingTimeConstant: 0)) == points)
    }

    @Test func reaches63PercentAfterOneTimeConstant() throws {
        let points = step(at: stride(from: 0.0, through: 1.0, by: 1.0 / 30).map { $0 })
        let smoothed = smoother.smooth(points, configuration: ReframingConfiguration(smoothingTimeConstant: 0.5))
        let atTau = try #require(smoothed.first { $0.timestamp >= time(0.5) })
        #expect(abs(atTau.point.x - 100 * (1 - exp(-1.0))) < 0.5)
    }

    @Test func responseDependsOnElapsedTimeNotFrameCount() throws {
        // 같은 계단 입력을 30fps와 고르지 않은 간격으로 샘플링해도 1초 뒤의 값이 같아야 한다.
        let configuration = ReframingConfiguration(smoothingTimeConstant: 0.4)
        let regular = smoother.smooth(step(at: stride(from: 0.0, through: 1.0, by: 1.0 / 30).map { $0 }), configuration: configuration)
        let irregular = smoother.smooth(step(at: [0, 0.01, 0.2, 0.25, 0.7, 1.0]), configuration: configuration)
        let a = try #require(regular.last?.point.x)
        let b = try #require(irregular.last?.point.x)
        #expect(abs(a - b) < 1e-9)
        #expect(abs(a - 100 * (1 - exp(-1.0 / 0.4))) < 1e-9)
    }

    @Test func reducesJitter() {
        // 960 주변에서 ±20픽셀씩 번갈아 흔들리는 입력.
        let points = (0..<90).map { TimedPoint(timestamp: time(Double($0) / 30), point: PixelPoint(x: 960 + ($0 % 2 == 0 ? 20 : -20), y: 0)) }
        let smoothed = smoother.smooth(points, configuration: ReframingConfiguration(smoothingTimeConstant: 0.5))
        func travel(_ points: [TimedPoint]) -> Double {
            zip(points, points.dropFirst()).reduce(0) { $0 + abs($1.1.point.x - $1.0.point.x) }
        }
        #expect(travel(smoothed) < travel(points) * 0.1)
    }
}

@Suite struct PersonFittedFramingTests {
    private let source = PixelSize(width: 3840, height: 2160)

    @Test func cropIsCenteredOnPersonWithMargin() {
        let configuration = ReframingConfiguration(personMargin: 0.1)
        let box = PixelRect(x: 1800, y: 900, width: 300, height: 900)
        let region = configuration.region(around: box, sourceSize: source)
        // 위아래로 박스 높이의 10%씩 여백이 있다.
        #expect(abs(region.height - 900 * 1.2) < 0.001)
        #expect(abs(region.width / region.height - 9.0 / 16.0) < 0.0001)
        #expect(abs(region.midX - box.midX) < 0.001)
        #expect(abs(region.midY - box.midY) < 0.001)
    }

    @Test func widePoseGrowsCropToContainWholeBox() {
        let configuration = ReframingConfiguration(personMargin: 0)
        // 팔을 벌려 박스가 9:16보다 옆으로 넓다.
        let box = PixelRect(x: 1000, y: 900, width: 800, height: 900)
        let region = configuration.region(around: box, sourceSize: source)
        #expect(region.width >= box.width - 0.001)
        #expect(region.height >= box.height - 0.001)
    }

    @Test func cropNeverExceedsSourceAndStaysInside() {
        let configuration = ReframingConfiguration(personMargin: 0.5)
        let box = PixelRect(x: 0, y: 100, width: 600, height: 2000)
        let region = configuration.region(around: box, sourceSize: source)
        #expect(region.height <= source.height + 0.001)
        #expect(region.x >= -0.001 && region.y >= -0.001 && region.maxX <= source.width + 0.001 && region.maxY <= source.height + 0.001)
    }

    @Test func cropPathFollowsPersonSize() {
        let target = TrackingTarget(trackID: 0, selectedAt: VideoTimestamp(seconds: 0), initialBox: PixelRect(x: 1800, y: 900, width: 300, height: 900))
        let observations = (0..<90).map { index in
            TrackingObservation(
                timestamp: VideoTimestamp(value: Int64(index) * 1001, timescale: 30000),
                boundingBox: PixelRect(x: 1800, y: 900, width: 300, height: 900), confidence: 1)
        }
        let path = DefaultCropPathGenerator().makeCropPath(
            from: TrackingTrajectory(target: target, observations: observations), sourceSize: source,
            configuration: ReframingConfiguration(personMargin: 0.1))
        #expect(path.keyframes.count == 90)
        for keyframe in path.keyframes {
            #expect(abs(keyframe.region.height - 1080) < 0.001)
            #expect(abs(keyframe.region.midX - 1950) < 0.001)
            #expect(abs(keyframe.region.midY - 1350) < 0.001)
        }
    }
}

@Suite struct ExportOptionTests {
    @Test func rangeTimeMapReturnsSourceTime() {
        let map = RangeTimeMap(ranges: [
            TimeSpan(start: time(10), end: time(12)), TimeSpan(start: time(20), end: time(25)),
        ])
        #expect(map.totalDuration == 7)
        #expect(map.sourceSeconds(forOutput: 0) == 10)
        #expect(map.sourceSeconds(forOutput: 1.5) == 11.5)
        #expect(map.sourceSeconds(forOutput: 2) == 20)
        #expect(map.sourceSeconds(forOutput: 6) == 24)
        #expect(map.sourceSeconds(forOutput: 99) == 25)
    }

    private func kept(sourceRate: Double, limit: Double, seconds: Double) -> Int {
        var limiter = FrameRateLimiter(maximumFrameRate: limit)
        var count = 0
        for index in 0..<Int(seconds * sourceRate) where limiter.keeps(Double(index) / sourceRate) { count += 1 }
        return count
    }

    @Test func frameRateLimiterKeepsEveryFrameAtOrBelowLimit() {
        #expect(kept(sourceRate: 30000.0 / 1001, limit: 30, seconds: 10) == 299)
        #expect(kept(sourceRate: 24, limit: 30, seconds: 10) == 240)
    }

    @Test func frameRateLimiterDropsFramesAboveLimit() {
        #expect(kept(sourceRate: 60, limit: 30, seconds: 10) == 300)
        #expect(abs(kept(sourceRate: 30, limit: 24, seconds: 10) - 240) <= 2)
    }

    @Test func bitRateScalesWithSizeAndCodec() {
        let size = PixelSize(width: 1080, height: 1920)
        let high = ExportConfiguration.bitRate(quality: .high, codec: .h264, outputSize: size, frameRate: 30)
        let low = ExportConfiguration.bitRate(quality: .low, codec: .h264, outputSize: size, frameRate: 30)
        let hevc = ExportConfiguration.bitRate(quality: .high, codec: .hevc, outputSize: size, frameRate: 30)
        #expect(high == 9_953_280)
        #expect(low < high && hevc < high)
    }

    @Test func trackedSpansSplitAtGaps() {
        let spans = trajectory([(0, 1), (0.1, 1), (0.2, 1), (5, 1), (5.1, 1)]).trackedSpans(maximumGap: 0.75)
        #expect(spans.count == 2)
        #expect(spans[0].duration == 0.2)
        #expect(spans[1].start == time(5))
    }
}

@Suite struct FramingModeTests {
    private let source = PixelSize(width: 3840, height: 2160)
    private let box = PixelRect(x: 1800, y: 600, width: 300, height: 1000)

    private func region(_ framing: FramingMode) -> PixelRect {
        var configuration = ReframingConfiguration(personMargin: 0.1)
        configuration.framing = framing
        return configuration.region(around: box, sourceSize: source)
    }

    @Test func tighterModesGiveSmallerCropsHigherUp() {
        let full = region(.fullBody), upper = region(.upperBody), close = region(.closeUp)
        #expect(full.height > upper.height && upper.height > close.height)
        #expect(full.midY > upper.midY && upper.midY > close.midY)
        // 클로즈업은 박스의 위 30%(높이 300)를 담는다. 그 영역이 9:16보다 옆으로 넓어 너비 300이 다 들어가도록 높이가 정해진다.
        #expect(abs(close.height - 300 / (9.0 / 16) * 1.2) < 1e-6)
        #expect(abs(close.midY - 750) < 1e-6)
    }

    @Test func everyModeStaysInsideSource() {
        let generator = DefaultCropPathGenerator()
        // 화면의 네 모서리 근처에 있는 박스들.
        let boxes = [
            PixelRect(x: 0, y: 0, width: 200, height: 700), PixelRect(x: 3700, y: 10, width: 140, height: 600),
            PixelRect(x: 5, y: 1500, width: 300, height: 660), PixelRect(x: 3500, y: 1400, width: 340, height: 760),
        ]
        for framing in FramingMode.allCases {
            var configuration = ReframingConfiguration(personMargin: 0.1)
            configuration.framing = framing
            let observations = boxes.enumerated().map {
                TrackingObservation(timestamp: time(Double($0.offset)), boundingBox: $0.element, confidence: 1)
            }
            let path = generator.makeCropPath(
                from: TrackingTrajectory(
                    target: TrackingTarget(trackID: 0, selectedAt: time(0), initialBox: boxes[0]), observations: observations),
                sourceSize: source, configuration: configuration)
            for keyframe in path.keyframes {
                let region = keyframe.region
                #expect(region.x >= -1e-6 && region.y >= -1e-6)
                #expect(region.x + region.width <= source.width + 1e-6 && region.y + region.height <= source.height + 1e-6)
                #expect(abs(region.width / region.height - 9.0 / 16) < 1e-6)
            }
        }
    }

    @Test func withoutLookAheadTheCropLagsBehind() throws {
        var samples: [(t: Double, x: Double)] = []
        for index in 0...30 { samples.append((t: Double(index) * 0.1, x: 600 + 80 * Double(index))) }
        func error(lookAhead: Bool) throws -> Double {
            var configuration = ReframingConfiguration(smoothingTimeConstant: 0.5)
            configuration.usesLookAhead = lookAhead
            let path = DefaultCropPathGenerator().makeCropPath(
                from: trajectory(samples), sourceSize: PixelSize(width: 3840, height: 2160), configuration: configuration)
            return abs(try #require(path.region(at: time(1.5))).midX - (600 + 800 * 1.5))
        }
        #expect(try error(lookAhead: true) < 20)
        #expect(try error(lookAhead: false) > 300)
    }
}

@Suite struct KeyTimestampTests {
    /// 가만히 있는 대상의 한가운데 프레임을 사용자가 옆으로 옮긴 경로.
    private func moved() -> TrackingTrajectory {
        trajectory((0...60).map { index in (t: Double(index) / 30, x: index == 30 ? 1200 : 900) })
    }

    @Test func manualFrameInsideTrackedSpanKeepsItsPosition() {
        let configuration = ReframingConfiguration(aspectRatio: .portrait9x16)
        let plain = DefaultCropPathGenerator().makeCropPath(from: moved(), sourceSize: hd, configuration: configuration)
        let pinned = DefaultCropPathGenerator(keyTimestamps: [time(1)]).makeCropPath(from: moved(), sourceSize: hd, configuration: configuration)
        // 정하지 않으면 앞뒤 위치와 평균되어 거의 움직이지 않는다.
        #expect(abs(plain.keyframes[30].region.midX - 900) < 60)
        // 정하면 옮긴 자리에 그대로 온다.
        #expect(abs(pinned.keyframes[30].region.midX - 1200) < 0.001)
        #expect(pinned.keyframes.count == plain.keyframes.count)
    }

    @Test func pathStaysContinuousAroundManualFrame() {
        // 수동 박스 앞뒤를 이어 채운 것처럼 서서히 옮겨 가는 경로.
        let samples = (0...60).map { index -> (t: Double, x: Double) in
            let distance = abs(Double(index) - 30)
            return (t: Double(index) / 30, x: 900 + 300 * max(0, 1 - distance / 15))
        }
        let path = DefaultCropPathGenerator(keyTimestamps: [time(1)])
            .makeCropPath(from: trajectory(samples), sourceSize: hd, configuration: ReframingConfiguration(aspectRatio: .portrait9x16))
        #expect(abs(path.keyframes[30].region.midX - 1200) < 0.001)
        var largestStep = 0.0
        for index in 1..<path.keyframes.count {
            largestStep = max(largestStep, abs(path.keyframes[index].region.midX - path.keyframes[index - 1].region.midX))
        }
        // 원래 경로는 한 프레임에 20픽셀씩 움직인다. 안정화한 경로가 그보다 크게 튀면 안 된다.
        #expect(largestStep <= 20.001)
    }

    @Test func keepsPositionWithoutLookAhead() {
        var configuration = ReframingConfiguration(aspectRatio: .portrait9x16)
        configuration.usesLookAhead = false
        let path = DefaultCropPathGenerator(keyTimestamps: [time(1)]).makeCropPath(from: moved(), sourceSize: hd, configuration: configuration)
        #expect(abs(path.keyframes[30].region.midX - 1200) < 0.001)
    }

    @Test func deadZoneDoesNotShiftManualFrame() {
        var configuration = ReframingConfiguration(aspectRatio: .portrait9x16)
        configuration.deadZone = 0.2
        // Dead Zone 반경(607.5 × 0.2 = 121.5픽셀)보다 조금만 옮긴 프레임.
        let samples = (0...60).map { index in (t: Double(index) / 30, x: index == 30 ? 1000.0 : 900.0) }
        let path = DefaultCropPathGenerator(keyTimestamps: [time(1)]).makeCropPath(from: trajectory(samples), sourceSize: hd, configuration: configuration)
        #expect(abs(path.keyframes[30].region.midX - 1000) < 0.001)
    }
}
