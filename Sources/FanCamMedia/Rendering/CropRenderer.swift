import CoreImage
import FanCamCore

/// 프레임에서 크롭 영역을 잘라 출력 크기로 맞춘다.
///
/// 내보내기와 미리보기가 이 함수 하나를 함께 쓴다. Core Image 좌표(원점 왼쪽 아래)로의 변환은 여기에만 있다.
public enum CropRenderer {
    /// - Parameters:
    ///   - crop: Source 좌표(표시 방향, 원점 왼쪽 위)의 크롭 영역.
    /// - Returns: 원점이 (0, 0)이고 크기가 `outputSize`인 이미지.
    public static func image(for frame: PixelBufferFrame, crop: PixelRect, outputSize: PixelSize) -> CIImage {
        // 표시 방향으로 돌리면 이미지의 범위가 (0, 0)에서 시작한다.
        let upright = frame.pixelBuffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }.oriented(frame.orientation)
        let flipped = CoordinateConverter.flippedVertically(crop, containerHeight: frame.displaySize.height)
        let region = CGRect(x: flipped.x, y: flipped.y, width: flipped.width, height: flipped.height)
        return upright
            .cropped(to: region)
            .transformed(by: CGAffineTransform(translationX: -region.minX, y: -region.minY))
            .transformed(by: CGAffineTransform(scaleX: outputSize.width / region.width, y: outputSize.height / region.height))
            .cropped(to: CGRect(x: 0, y: 0, width: outputSize.width, height: outputSize.height))
    }
}
