import CoreVideo
import FanCamCore

/// 박스 안 몸통 영역의 색 분포로 외형을 요약한다. 외부 모델 없이 픽셀 버퍼를 직접 읽는다.
///
/// 옷 색이 다른 사람을 구분하는 데는 쓸 만하지만, 조명이 바뀌거나 같은 옷을 입은 사람끼리는 구분하지 못한다.
public struct ColorHistogramReIdentifier: PersonReIdentifier {
    /// 정규화한 색 히스토그램. 밝기 3칸 x Cb 8칸 x Cr 8칸이다.
    public struct Descriptor: Sendable, Equatable {
        public var bins: [Float]

        /// `other`를 `rate`만큼 섞는다. 조명과 자세가 천천히 바뀌는 것을 따라가는 데 쓴다.
        public func blended(with other: Descriptor, rate: Float) -> Descriptor {
            Descriptor(bins: zip(bins, other.bins).map { $0 * (1 - rate) + $1 * rate })
        }
    }

    /// 밝기를 나누는 칸 수.
    public var lumaBins: Int
    /// Cb와 Cr을 각각 나누는 칸 수. 클수록 비슷한 색을 더 잘게 구분한다.
    public var chromaBins: Int

    /// 몸통을 위아래로 나누는 띠의 수. 띠마다 히스토그램을 따로 만들어 "위는 흰색, 아래는 회색" 같은 배치를 구분한다.
    /// 1이면 몸통 전체를 한 덩어리로 본다.
    public var bands: Int

    /// 참이면 프레임 전체의 평균 색을 빼고 센다. 무대 조명의 색이 바뀌어도 옷 색이 덜 달라지게 하려는 것이다.
    public var normalizesIllumination = false

    public init(lumaBins: Int = 3, chromaBins: Int = 8, bands: Int = 1, normalizesIllumination: Bool = false) {
        self.normalizesIllumination = normalizesIllumination
        self.lumaBins = lumaBins
        self.chromaBins = chromaBins
        self.bands = max(1, bands)
    }

    /// 박스에서 머리와 다리를 뺀 몸통 영역. 배경이 덜 섞이도록 좌우도 조금 줄인다.
    static func torso(of box: PixelRect) -> PixelRect {
        PixelRect(x: box.x + box.width * 0.2, y: box.y + box.height * 0.12, width: box.width * 0.6, height: box.height * 0.53)
    }

    public func describe(_ box: PixelRect, in frame: PixelBufferFrame) async throws -> Descriptor {
        let rotation: VideoRotation = switch frame.orientation {
        case .right: .cw90
        case .down: .cw180
        case .left: .cw270
        default: .none
        }
        return frame.pixelBuffer.withUnsafeBuffer { buffer in
            let stored = PixelSize(width: Double(CVPixelBufferGetWidth(buffer)), height: Double(CVPixelBufferGetHeight(buffer)))
            let torso = Self.torso(of: box)
            let shift = normalizesIllumination ? Self.chromaShift(of: buffer) : (cb: 0, cr: 0)
            var bins: [Float] = []
            for band in 0..<bands {
                let slice = PixelRect(
                    x: torso.x, y: torso.y + torso.height * Double(band) / Double(bands), width: torso.width, height: torso.height / Double(bands))
                let region = CoordinateConverter.storedRect(fromSource: slice, rotation: rotation, storedSize: stored)
                // 띠마다 합이 1/bands가 되게 해서, 전체 유사도가 띠별 유사도의 평균이 되게 한다.
                bins += Self.histogram(of: buffer, in: region, lumaBins: lumaBins, chromaBins: chromaBins, shift: shift).bins.map { $0 / Float(bands) }
            }
            return Descriptor(bins: bins)
        }
    }

    /// Bhattacharyya 계수. 두 분포가 같으면 1, 겹치지 않으면 0이다.
    public func similarity(_ a: Descriptor, _ b: Descriptor) -> Double {
        Double(zip(a.bins, b.bins).reduce(Float(0)) { $0 + ($1.0 * $1.1).squareRoot() })
    }

    /// NV12 버퍼의 영역을 격자로 샘플링해 히스토그램을 만든다.
    private static func histogram(of buffer: CVPixelBuffer, in region: PixelRect, lumaBins: Int, chromaBins: Int, shift: (cb: Int, cr: Int)) -> Descriptor {
        var bins = [Float](repeating: 0, count: lumaBins * chromaBins * chromaBins)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return Descriptor(bins: bins) }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(buffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(buffer, 1)

        let left = max(0, Int(region.x)), right = min(width, Int(region.maxX))
        let top = max(0, Int(region.y)), bottom = min(height, Int(region.maxY))
        guard right > left, bottom > top else { return Descriptor(bins: bins) }
        let stepX = max(1, (right - left) / 48), stepY = max(1, (bottom - top) / 64)
        let luma = lumaBase.assumingMemoryBound(to: UInt8.self)
        let chroma = chromaBase.assumingMemoryBound(to: UInt8.self)

        var total: Float = 0
        for y in stride(from: top, to: bottom, by: stepY) {
            let chromaY = min(chromaHeight - 1, y / 2)
            for x in stride(from: left, to: right, by: stepX) {
                let chromaX = min(chromaWidth - 1, x / 2)
                let l = Int(luma[y * lumaStride + x]) * lumaBins / 256
                let cb = min(255, max(0, Int(chroma[chromaY * chromaStride + chromaX * 2]) + shift.cb)) * chromaBins / 256
                let cr = min(255, max(0, Int(chroma[chromaY * chromaStride + chromaX * 2 + 1]) + shift.cr)) * chromaBins / 256
                bins[(l * chromaBins + cb) * chromaBins + cr] += 1
                total += 1
            }
        }
        if total > 0 { for index in bins.indices { bins[index] /= total } }
        return Descriptor(bins: bins)
    }

    /// 프레임 전체의 평균 Cb, Cr을 중립(128)으로 옮기는 데 필요한 이동량.
    private static func chromaShift(of buffer: CVPixelBuffer) -> (cb: Int, cr: Int) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) == 2, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return (0, 0) }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 1), height = CVPixelBufferGetHeightOfPlane(buffer, 1)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let chroma = base.assumingMemoryBound(to: UInt8.self)
        var sumCb = 0, sumCr = 0, count = 0
        for y in stride(from: 0, to: height, by: max(1, height / 36)) {
            for x in stride(from: 0, to: width, by: max(1, width / 64)) {
                sumCb += Int(chroma[y * rowBytes + x * 2])
                sumCr += Int(chroma[y * rowBytes + x * 2 + 1])
                count += 1
            }
        }
        guard count > 0 else { return (0, 0) }
        return (128 - sumCb / count, 128 - sumCr / count)
    }
}
