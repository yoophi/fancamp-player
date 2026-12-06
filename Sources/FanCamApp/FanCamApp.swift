import AppKit
import SwiftUI

@main
struct FanCamApp: App {
    @State private var model = AppModel(dependencies: .live())

    init() {
        // 번들 없이 실행 파일로 띄워도 Dock에 나타나고 창이 앞으로 오게 한다.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("AutoFanCam") {
            ContentView(model: model)
                .frame(minWidth: 1100, minHeight: 700)
                .task {
                    // 환경 변수로 영상이나 편집 문서의 경로를 주면 바로 연다.
                    // 실행 인자로 경로를 주면 AppKit이 문서 열기 요청으로 받아들여 창을 띄우지 않으므로 인자는 쓰지 않는다.
                    if let path = ProcessInfo.processInfo.environment["FANCAM_VIDEO"] {
                        if let folder = ProcessInfo.processInfo.environment["FANCAM_UI_TEST"] {
                            // 화면 검증 모드. 정해진 순서로 조작하고 단계마다 창을 PNG로 저장한 뒤 끝낸다.
                            await UITestRunner.run(model: model, video: URL(fileURLWithPath: path), folder: URL(fileURLWithPath: folder))
                        } else {
                            await model.open(URL(fileURLWithPath: path))
                        }
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("새 문서") { model.newDocument() }.keyboardShortcut("n")
                    .disabled(model.isBusy)
                Button("새 팬캠 시작") { model.startNewFanCam() }.keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.videoURL == nil || model.isBusy)
                Divider()
                Button("열기…") { DocumentPanels.open(model) }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("문서 저장") { DocumentPanels.save(model) }.keyboardShortcut("s")
                    .disabled(model.videoURL == nil || model.isBusy)
                Button("다른 이름으로 저장…") { DocumentPanels.saveAs(model) }.keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.videoURL == nil || model.isBusy)
            }
            CommandMenu("타임라인") {
                Button("확대") { model.zoomTimeline(by: 2) }.keyboardShortcut("=")
                    .disabled(model.videoURL == nil || model.timelineZoom >= max(1, model.duration))
                Button("축소") { model.zoomTimeline(by: 0.5) }.keyboardShortcut("-")
                    .disabled(model.timelineZoom <= 1)
                Button("전체 보기") { model.timelineZoom = 1 }.keyboardShortcut("0")
                    .disabled(model.timelineZoom <= 1)
            }
        }

        // 결과 미리보기만 따로 띄우는 창. 본 창과 같은 재생 위치를 보여 준다.
        Window("결과 미리보기", id: PreviewWindow.id) {
            PreviewView(model: model, showsOpenWindowButton: false)
                .frame(minWidth: 240, minHeight: 320)
        }
        .defaultSize(width: 450, height: 800)
    }
}
