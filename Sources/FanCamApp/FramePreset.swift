import FanCamCore

/// 올릴 곳에 맞춘 화면 비율.
///
/// 2026-12에 조사한 값이다. YouTube Shorts와 Instagram Reels는 9:16, 1080x1920이 표준이고
/// Instagram 피드의 세로 영상은 4:5, 1080x1350이다. 공식 문서가 아닌 여러 안내 글에서 일치하는 값을 썼다.
/// 화면 위 버튼에 가려지는 영역(세이프존)은 출처마다 수치가 달라 반영하지 않았다.
enum FramePreset: String, CaseIterable, Identifiable {
    case shorts, reels, instagramFeed, square, landscape, original

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shorts: "YouTube Shorts (9:16)"
        case .reels: "Instagram Reels (9:16)"
        case .instagramFeed: "Instagram 피드 (4:5)"
        case .square: "정사각형 (1:1)"
        case .landscape: "가로 (16:9)"
        case .original: "원본 비율"
        }
    }

    /// `original`은 영상의 비율을 따른다. 영상을 아직 열지 않았으면 16:9로 본다.
    func aspectRatio(source: PixelSize?) -> AspectRatio {
        switch self {
        case .shorts, .reels: return .portrait9x16
        case .instagramFeed: return .portrait4x5
        case .square: return .square
        case .landscape: return .landscape16x9
        case .original:
            guard let source, source.width >= 1, source.height >= 1 else { return .landscape16x9 }
            let width = Int(source.width.rounded()), height = Int(source.height.rounded())
            func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
            let divisor = max(1, gcd(width, height))
            return AspectRatio(width: width / divisor, height: height / divisor)
        }
    }
}

/// 내보낼 해상도. 짧은 변의 길이로 고른다. 9:16에서 1080이면 1080x1920이다.
enum ExportResolution: Int, CaseIterable, Identifiable {
    case p720 = 720, p1080 = 1080, p1440 = 1440, p2160 = 2160

    var id: Int { rawValue }
    var title: String { "\(rawValue)p" }

    func outputSize(for aspectRatio: AspectRatio) -> PixelSize {
        let long = Double(rawValue) * Double(max(aspectRatio.width, aspectRatio.height)) / Double(min(aspectRatio.width, aspectRatio.height))
        return aspectRatio.outputSize(longSide: Int(long.rounded()))
    }
}
