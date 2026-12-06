import Testing
@testable import FanCamCore

@Suite struct CoordinateTests {
    let hd = PixelSize(width: 1920, height: 1080)

    @Test func visionRectFlipsYAndSubtractsHeight() {
        // Vision에서 왼쪽 아래 모서리에 붙은 박스는 Source에서 아래쪽에 있다.
        let source = CoordinateConverter.sourceRect(fromVision: UnitRect(x: 0, y: 0, width: 0.5, height: 0.25), sourceSize: hd)
        #expect(source == PixelRect(x: 0, y: 810, width: 960, height: 270))
        // Vision에서 위쪽 가장자리에 붙은 박스는 Source에서 y가 0이다.
        let top = CoordinateConverter.sourceRect(fromVision: UnitRect(x: 0.25, y: 0.75, width: 0.5, height: 0.25), sourceSize: hd)
        #expect(top == PixelRect(x: 480, y: 0, width: 960, height: 270))
    }

    @Test(arguments: [
        PixelRect(x: 0, y: 0, width: 1920, height: 1080),
        PixelRect(x: 123.5, y: 77.25, width: 311, height: 640.5),
        PixelRect(x: 1800, y: 1000, width: 120, height: 80),
    ])
    func visionRoundTripIsWithinHalfPixel(rect: PixelRect) {
        let back = CoordinateConverter.sourceRect(
            fromVision: CoordinateConverter.visionRect(fromSource: rect, sourceSize: hd), sourceSize: hd)
        #expect(abs(back.x - rect.x) < 0.5)
        #expect(abs(back.y - rect.y) < 0.5)
        #expect(abs(back.width - rect.width) < 0.5)
        #expect(abs(back.height - rect.height) < 0.5)
    }

    @Test func aspectFitLetterboxesWideVideoInTallView() {
        let view = PixelSize(width: 960, height: 1000)
        let fit = CoordinateConverter.AspectFit(sourceSize: hd, viewSize: view)
        #expect(fit.scale == 0.5)
        #expect(fit.offsetX == 0)
        #expect(fit.offsetY == 230)   // (1000 - 540) / 2
        let rect = CoordinateConverter.viewRect(
            fromSource: PixelRect(x: 100, y: 200, width: 300, height: 400), sourceSize: hd, viewSize: view)
        #expect(rect == PixelRect(x: 50, y: 330, width: 150, height: 200))
    }

    @Test func aspectFitPillarboxesWideVideoInWiderView() {
        let fit = CoordinateConverter.AspectFit(sourceSize: hd, viewSize: PixelSize(width: 2400, height: 1080))
        #expect(fit.scale == 1)
        #expect(fit.offsetX == 240)
        #expect(fit.offsetY == 0)
    }

    @Test(arguments: [
        PixelSize(width: 960, height: 1000), PixelSize(width: 2400, height: 1080), PixelSize(width: 333, height: 777),
    ])
    func viewRoundTrip(view: PixelSize) throws {
        let point = PixelPoint(x: 640, y: 360)
        let inView = CoordinateConverter.viewRect(
            fromSource: PixelRect(x: point.x, y: point.y, width: 0, height: 0), sourceSize: hd, viewSize: view)
        let back = try #require(CoordinateConverter.sourcePoint(
            fromView: PixelPoint(x: inView.x, y: inView.y), sourceSize: hd, viewSize: view))
        #expect(abs(back.x - point.x) < 0.5)
        #expect(abs(back.y - point.y) < 0.5)
    }

    @Test func clickInLetterboxIsIgnored() {
        let view = PixelSize(width: 960, height: 1000)
        #expect(CoordinateConverter.sourcePoint(fromView: PixelPoint(x: 100, y: 10), sourceSize: hd, viewSize: view) == nil)
        #expect(CoordinateConverter.sourcePoint(fromView: PixelPoint(x: 100, y: 990), sourceSize: hd, viewSize: view) == nil)
        #expect(CoordinateConverter.sourcePoint(fromView: PixelPoint(x: 100, y: 500), sourceSize: hd, viewSize: view) != nil)
    }

    @Test func outputPointScalesFromCrop() {
        let crop = PixelRect(x: 600, y: 0, width: 607.5, height: 1080)
        let output = PixelSize(width: 1080, height: 1920)
        #expect(CoordinateConverter.outputPoint(fromSource: PixelPoint(x: 600, y: 0), crop: crop, outputSize: output) == PixelPoint(x: 0, y: 0))
        let corner = CoordinateConverter.outputPoint(fromSource: PixelPoint(x: 1207.5, y: 1080), crop: crop, outputSize: output)
        #expect(abs(corner.x - 1080) < 1e-9)
        #expect(abs(corner.y - 1920) < 1e-9)
    }

    @Test func verticalFlipIsItsOwnInverse() {
        let rect = PixelRect(x: 10, y: 20, width: 30, height: 40)
        let flipped = CoordinateConverter.flippedVertically(rect, containerHeight: 1080)
        #expect(flipped == PixelRect(x: 10, y: 1020, width: 30, height: 40))
        #expect(CoordinateConverter.flippedVertically(flipped, containerHeight: 1080) == rect)
    }

    @Test(arguments: VideoRotation.allCases)
    func displaySizeSwapsForQuarterTurns(rotation: VideoRotation) {
        let display = rotation.displaySize(forStored: hd)
        switch rotation {
        case .none, .cw180: #expect(display == hd)
        case .cw90, .cw270: #expect(display == PixelSize(width: 1080, height: 1920))
        }
    }
}

@Suite struct GeometryTests {
    @Test func iou() {
        let a = PixelRect(x: 0, y: 0, width: 100, height: 100)
        #expect(a.iou(a) == 1)
        #expect(a.iou(PixelRect(x: 200, y: 0, width: 100, height: 100)) == 0)
        // 절반이 겹치면 50 / 150
        #expect(abs(a.iou(PixelRect(x: 50, y: 0, width: 100, height: 100)) - 1.0 / 3.0) < 1e-12)
        // 모서리만 닿으면 겹치지 않는다
        #expect(a.iou(PixelRect(x: 100, y: 100, width: 10, height: 10)) == 0)
    }

    @Test func movedInsideKeepsSize() {
        let bounds = PixelSize(width: 1920, height: 1080)
        #expect(PixelRect(x: -50, y: -10, width: 600, height: 1080).moved(inside: bounds) == PixelRect(x: 0, y: 0, width: 600, height: 1080))
        #expect(PixelRect(x: 1500, y: 200, width: 600, height: 1080).moved(inside: bounds) == PixelRect(x: 1320, y: 0, width: 600, height: 1080))
        #expect(PixelRect(x: 100, y: 0, width: 600, height: 1080).moved(inside: bounds) == PixelRect(x: 100, y: 0, width: 600, height: 1080))
    }
}
