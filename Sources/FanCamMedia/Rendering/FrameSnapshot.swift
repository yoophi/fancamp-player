import CoreGraphics
import CoreImage
import CoreText
import FanCamCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 프레임에 박스를 그려 PNG로 저장한다. 검출과 추적 결과를 눈으로 확인하는 데 쓴다.
public enum FrameSnapshot {
    public struct Box: Sendable {
        public enum Style: Sendable { case detection, target, crop }
        public var rect: PixelRect
        public var label: String?
        public var style: Style

        public init(rect: PixelRect, label: String? = nil, style: Style = .detection) {
            self.rect = rect
            self.label = label
            self.style = style
        }
    }

    /// - Parameter maxDimension: 저장할 이미지의 긴 변 최대 길이. 원본보다 작으면 줄인다.
    public static func write(frame: PixelBufferFrame, boxes: [Box], to url: URL, maxDimension: Double = 1920) throws {
        let source = frame.displaySize
        let scale = min(1, maxDimension / max(source.width, source.height))
        let width = Int((source.width * scale).rounded())
        let height = Int((source.height * scale).rounded())

        // 표시 방향으로 돌린 뒤 줄인다.
        let image = frame.pixelBuffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
            .oriented(frame.orientation)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let rendered = context.createCGImage(image, from: CGRect(x: 0, y: 0, width: width, height: height)),
              let canvas = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FanCamMediaError.renderFailed("스냅샷 이미지를 만들지 못했다") }

        canvas.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))
        for box in boxes {
            // Source 좌표(원점 왼쪽 위)를 CGContext 좌표(원점 왼쪽 아래)로 바꾼다.
            let flipped = CoordinateConverter.flippedVertically(box.rect, containerHeight: source.height)
            let rect = CGRect(x: flipped.x * scale, y: flipped.y * scale, width: flipped.width * scale, height: flipped.height * scale)
            let color: CGColor = switch box.style {
            case .detection: CGColor(red: 1, green: 0.85, blue: 0, alpha: 1)
            case .target: CGColor(red: 0.1, green: 1, blue: 0.3, alpha: 1)
            case .crop: CGColor(red: 0.2, green: 0.6, blue: 1, alpha: 1)
            }
            canvas.setStrokeColor(color)
            canvas.setLineWidth(box.style == .detection ? 2 : 4)
            canvas.stroke(rect)
            if let label = box.label {
                let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 22, nil)
                let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
                let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, label as CFString, attributes)!)
                canvas.textPosition = CGPoint(x: rect.minX + 4, y: rect.maxY + 6)
                CTLineDraw(line, canvas)
            }
        }

        guard let output = canvas.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw FanCamMediaError.renderFailed("PNG 파일을 만들지 못했다: \(url.path)") }
        CGImageDestinationAddImage(destination, output, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw FanCamMediaError.renderFailed("PNG 파일을 쓰지 못했다: \(url.path)")
        }
    }
}

extension AssetReaderFrameProvider {
    /// `seconds` 이후의 첫 프레임. 없으면 nil이다.
    public func frame(atOrAfter seconds: Double) async throws -> PixelBufferFrame? {
        let start = VideoTimestamp(seconds: max(0, seconds))
        let span = TimeSpan(start: start, end: VideoTimestamp(seconds: seconds + 2))
        for try await frame in frames(in: span) where frame.timestamp >= start {
            return frame
        }
        return nil
    }
}
