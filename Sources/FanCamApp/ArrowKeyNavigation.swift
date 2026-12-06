import AppKit

/// 화살표 키로 재생 위치를 옮긴다. 화살표는 1초, Shift는 한 프레임, Option은 10초다. M은 수동 박스다.
///
/// SwiftUI의 숨은 버튼 단축키는 Shift+화살표를 화살표와 구분하지 못하는 경우가 있어 키 입력을 직접 본다.
@MainActor enum ArrowKeyNavigation {
    private static var monitor: Any?

    static func install(_ model: AppModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak model] event in
            guard let model, handle(event, model: model) else { return event }
            return nil
        }
    }

    /// 처리했으면 참을 돌려준다.
    static func handle(_ event: NSEvent, model: AppModel) -> Bool {
        // ⌘=, ⌘-, ⌘0: 타임라인 확대, 축소, 전체 보기. 메뉴에도 있지만 창이 키 창이 아닐 때도 듣게 여기서 처리한다.
        if [24, 27, 29].contains(event.keyCode), event.modifierFlags.intersection([.shift, .option, .command, .control]) == .command {
            guard model.videoURL != nil, !(event.window is NSPanel) else { return false }
            switch event.keyCode {
            case 24: model.zoomTimeline(by: 2)
            case 27: model.zoomTimeline(by: 0.5)
            default: model.timelineZoom = 1
            }
            return true
        }
        // ⌘N: 새 문서, ⇧⌘N: 새 팬캠 시작. 메뉴에도 있다.
        if event.keyCode == 45 {
            let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
            guard flags == .command || flags == [.command, .shift], !model.isBusy else { return false }
            if let window = event.window, window.isSheet || window is NSPanel { return false }
            if flags == .command {
                model.newDocument()
            } else {
                guard model.videoURL != nil else { return false }
                model.startNewFanCam()
            }
            return true
        }
        // [ : 공백 시작, ] : 공백 끝.
        if event.keyCode == 33 || event.keyCode == 30 {
            guard event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty, model.videoURL != nil, !model.isBusy else { return false }
            if event.window?.firstResponder is NSText { return false }
            if let window = event.window, window.isSheet || window is NSPanel { return false }
            if event.keyCode == 33 { model.markBlankStart() } else { model.markBlankEnd() }
            return true
        }
        guard event.keyCode == 123 || event.keyCode == 124 || event.keyCode == 46 else { return false }
        guard model.videoURL != nil, model.analysisProgress == nil else { return false }
        // 글자를 입력하는 중이면 화살표는 커서를 옮기는 데 쓴다.
        if event.window?.firstResponder is NSText { return false }
        // 열기·저장 창 같은 다른 창에서는 건드리지 않는다.
        if let window = event.window, window.isSheet || window is NSPanel { return false }
        if event.keyCode == 46 {
            // M: 이 프레임에 수동 박스를 둔다.
            guard event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty, !model.isBusy else { return false }
            model.beginManualBox()
            return true
        }
        let direction: Double = event.keyCode == 124 ? 1 : -1
        let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
        switch flags {
        case []: model.skip(seconds: direction)
        case .shift: model.step(frames: Int(direction))
        case .option: model.skip(seconds: direction * 10)
        default: return false
        }
        return true
    }
}
