import AVFoundation
import AppKit
import FanCamCore
import SwiftUI

/// `AVPlayerLayer`를 담는 뷰. `crop`을 주면 그 영역만 뷰를 채우게 보여 준다.
///
/// 원본 화면과 결과 미리보기가 같은 `AVPlayer`를 쓰므로 두 화면은 항상 같은 시점을 보여 준다. 다시 인코딩하지 않는다.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    /// 표시 방향 픽셀 좌표(원점 왼쪽 위)의 크롭 영역과 원본 크기. nil이면 영상 전체를 비율에 맞춰 보여 준다.
    var crop: (region: PixelRect, sourceSize: PixelSize)?

    func makeNSView(context: Context) -> PlayerLayerHost {
        PlayerLayerHost(player: player)
    }

    func updateNSView(_ view: PlayerLayerHost, context: Context) {
        view.crop = crop
        view.applyLayout()
    }
}

final class PlayerLayerHost: NSView {
    private let playerLayer: AVPlayerLayer
    var crop: (region: PixelRect, sourceSize: PixelSize)?

    init(player: AVPlayer) {
        playerLayer = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        // 레이어를 직접 만들어 넣는다. 이렇게 하면 좌표의 원점이 왼쪽 아래로 고정된다.
        let root = CALayer()
        root.masksToBounds = true
        root.backgroundColor = NSColor.black.cgColor
        root.addSublayer(playerLayer)
        layer = root
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:)는 쓰지 않는다") }

    override func layout() {
        super.layout()
        applyLayout()
    }

    func applyLayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let crop, crop.region.width > 0, crop.region.height > 0 else {
            playerLayer.videoGravity = .resizeAspect
            playerLayer.frame = bounds
            return
        }
        // 크롭 영역이 뷰를 꽉 채우도록 영상 레이어를 키우고 옮긴다.
        let scaleX = bounds.width / crop.region.width
        let scaleY = bounds.height / crop.region.height
        playerLayer.videoGravity = .resize
        playerLayer.frame = CGRect(
            x: -crop.region.x * scaleX,
            // 레이어 좌표는 원점이 왼쪽 아래다. 크롭의 아래쪽 여백만큼 내린다.
            y: -(crop.sourceSize.height - crop.region.maxY) * scaleY,
            width: crop.sourceSize.width * scaleX,
            height: crop.sourceSize.height * scaleY)
    }
}
