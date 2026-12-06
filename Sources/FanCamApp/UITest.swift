import AVFoundation
import AppKit
import FanCamCore
import FanCamMedia
import SwiftUI

/// 화면 검증 모드의 상태. 환경 변수 `FANCAM_UI_TEST`에 폴더를 주면 켜진다.
///
/// 화면 캡처 권한 없이 앱의 화면을 확인하려고 만들었다. 앱이 자기 창을 직접 PNG로 그린다.
/// `AVPlayerLayer`는 그렇게 그려지지 않으므로, 이 모드에서는 같은 자리에 현재 프레임의 정지 이미지를 놓는다.
/// 위치와 크기를 정하는 계산은 실제 재생 화면과 같은 것을 쓴다.
@Observable @MainActor final class UITestState {
    static let shared = UITestState()
    static let isEnabled = ProcessInfo.processInfo.environment["FANCAM_UI_TEST"] != nil

    /// 현재 프레임. nil이 아니면 영상 자리에 이 이미지를 그린다.
    var still: NSImage?
    /// 화면 요소의 위치(SwiftUI 전역 좌표). 마우스 이벤트를 만들 때 쓴다.
    @ObservationIgnored var frames: [String: CGRect] = [:]
}

extension View {
    /// 검증 모드에서 이 뷰의 위치를 기록한다.
    @ViewBuilder func uiTestFrame(_ name: String) -> some View {
        if UITestState.isEnabled {
            background(GeometryReader { geometry in
                Color.clear.onChange(of: geometry.frame(in: .global), initial: true) { _, frame in
                    UITestState.shared.frames[name] = frame
                }
            })
        } else {
            self
        }
    }
}

/// 영상이 보이는 자리. 보통은 `AVPlayerLayer`이고 검증 모드에서는 정지 이미지다.
struct VideoSurface: View {
    let player: AVPlayer
    var crop: (region: PixelRect, sourceSize: PixelSize)?

    var body: some View {
        if UITestState.isEnabled, let still = UITestState.shared.still {
            GeometryReader { geometry in
                if let crop, crop.region.width > 0, crop.region.height > 0 {
                    // `PlayerLayerHost.applyLayout`과 같은 계산이다. 크롭 영역이 뷰를 꽉 채우게 키우고 옮긴다.
                    let scaleX = geometry.size.width / crop.region.width
                    let scaleY = geometry.size.height / crop.region.height
                    Image(nsImage: still).resizable()
                        .frame(width: crop.sourceSize.width * scaleX, height: crop.sourceSize.height * scaleY)
                        .offset(x: -crop.region.x * scaleX, y: -crop.region.y * scaleY)
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                        .clipped()
                } else {
                    Image(nsImage: still).resizable().aspectRatio(contentMode: .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .background(.black)
            .background(PlayerLayerView(player: player, crop: nil))
        } else {
            PlayerLayerView(player: player, crop: crop)
        }
    }
}

/// 정해진 순서로 앱을 조작하고 단계마다 창을 PNG로 저장한다.
@MainActor enum UITestRunner {
    private static var folder = URL(fileURLWithPath: "/tmp")
    private static var log: [String] = []
    private static var index = 0

    static func run(model: AppModel, video: URL, folder: URL) async {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let at = Double(ProcessInfo.processInfo.environment["FANCAM_UI_TEST_AT"] ?? "") ?? 64
        let person = Int(ProcessInfo.processInfo.environment["FANCAM_UI_TEST_PERSON"] ?? "") ?? 2

        if ProcessInfo.processInfo.environment["FANCAM_UI_TEST_ONLY"] == "newdoc" {
            await model.open(video)
            await pause(1.0)
            await newDocumentFlow(model, video: video, folder: folder)
            try? log.joined(separator: "\n").write(to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            NSApplication.shared.terminate(nil)
            return
        }

        // 내보내기만 여러 번 되풀이한다. 드물게 멈추는 일을 찾을 때 쓴다. 재생 중일 때와 앱이 뒤에 있을 때를 섞는다.
        if ProcessInfo.processInfo.environment["FANCAM_UI_TEST_ONLY"] == "exportloop",
           let documentPath = ProcessInfo.processInfo.environment["FANCAM_UI_TEST_DOC"] {
            await model.open(URL(fileURLWithPath: documentPath))
            await pause(1.5)
            let rounds = Int(ProcessInfo.processInfo.environment["FANCAM_UI_TEST_ROUNDS"] ?? "") ?? 20
            // FANCAM_UI_TEST_FULL이 있으면 영상 전체를 내보내고, 내보내는 동안 재생 위치를 계속 옮긴다.
            let full = ProcessInfo.processInfo.environment["FANCAM_UI_TEST_FULL"] != nil
            model.exportsTrackedOnly = !full
            model.exportResolution = .p720
            model.exportMaximumFrameRate = 15
            var failures = 0
            for round in 1...rounds {
                let playing = round % 2 == 0, front = round % 4 < 2
                // 사용자가 쓰는 앱을 가리지 않게, 앞으로 가져오는 것은 환경 변수로 켰을 때만 한다.
                if ProcessInfo.processInfo.environment["FANCAM_UI_TEST_FRONT"] != nil {
                    if front { NSApplication.shared.activate(ignoringOtherApps: true) } else { NSApplication.shared.deactivate() }
                }
                model.seek(to: model.trackedSpans.first?.lowerBound ?? 0)
                await pause(0.4)
                if playing != model.isPlaying { model.togglePlay() }
                let started = Date()
                model.export(to: folder.appendingPathComponent("loop.mp4"))
                await pause(0.3)
                var step = 0
                while model.exportProgress != nil {
                    await pause(0.2)
                    step += 1
                    if full, step % 5 == 0 { model.seek(to: Double((step * 37) % max(1, Int(model.duration)))) }
                }
                let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.contains("partial") }
                if !leftovers.isEmpty { note("[되풀이 \(round)] 남은 임시 파일: \(leftovers)") }
                let ok = model.status.hasPrefix("내보냈습니다")
                if !ok { failures += 1 }
                note(String(format: "[되풀이 %d] 재생 중 %@, 앱이 앞 %@: %.1f초, %@", round, playing ? "예" : "아니오", NSApplication.shared.isActive ? "예" : "아니오", Date().timeIntervalSince(started), ok ? "내보냄" : model.status))
                if model.isPlaying { model.togglePlay() }
                try? log.joined(separator: "\n").write(to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            }
            note("[되풀이] \(rounds)번 가운데 실패 \(failures)번")
            try? log.joined(separator: "\n").write(to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            NSApplication.shared.terminate(nil)
            return
        }

        await model.open(video)
        await pause(1.0)
        model.seek(to: at)
        await snap(model, "open")

        await model.detectPeople()
        await snap(model, "detect")
        note("검출 \(model.detections.count)명")

        acceptFirstMouse()
        // 검출 상자를 클릭해 대상을 지정한다.
        if model.detections.indices.contains(person), let source = model.sourceSize, let rect = videoRect(source) {
            let box = model.detections[person].boundingBox
            let scale = rect.width / source.width
            await drag(from: CGPoint(x: rect.minX + box.midX * scale, y: rect.minY + box.midY * scale), to: CGPoint(x: rect.minX + box.midX * scale, y: rect.minY + box.midY * scale))
            note("검출 상자 클릭: 지정 \(model.seeds.count)곳, 추적 시작 \(model.analysisProgress != nil)")
            if model.seeds.isEmpty { model.select(model.detections[person]) }
        }
        await pause(2.5)
        await snap(model, "tracking-live")
        while model.analysisProgress != nil { await pause(0.3) }
        note("추적 끝: 구간 \(model.trackedSpans.count)개, 끊긴 구간 \(model.failures.count)개, 지정 \(model.seeds.count)곳")
        model.seek(to: at - 2)
        await snap(model, "tracked")

        // 끊긴 구간을 고른다.
        if let failure = model.failures.first {
            model.selectSegment(at: failure.span.start.seconds + 0.05)
            await snap(model, "failure-selected")
            // 그 구간 안의 프레임에 수동 박스를 그리는 상태.
            model.seek(to: failure.span.start.seconds + 0.6)
            await pause(0.3)
            model.beginManualBox()
            await snap(model, "manual-draw-mode")
            // 끌어서 그리기를 끝냈을 때 화면이 부르는 것과 같은 동작이다.
            if let source = model.sourceSize {
                let last = model.lastTrackedBox ?? PixelRect(x: source.width * 0.4, y: source.height * 0.4, width: 300, height: 800)
                model.addManualBox(last)
                note("박스를 그린 뒤 수동 박스 \(model.manualBoxes.count)개, 그리기 상태 \(model.isDrawingManualBox)")
            }
            await snap(model, "manual-box-drawn")
            // M 키: 이미 수동 박스가 있는 프레임이므로 편집 상태가 된다.
            await key("m")
            note("M 키 뒤 편집 상태 \(model.isEditingManualBox)")
            await snap(model, "manual-edit-handles")
            // 오른쪽 아래 점을 끌었을 때와 같은 동작이다.
            if let manual = model.manualBoxAtCurrentTime {
                model.updateManualBox(manual, to: PixelRect(x: manual.box.x, y: manual.box.y, width: manual.box.width + 120, height: manual.box.height + 80))
                model.isEditingManualBox = true
                if let after = model.manualBoxAtCurrentTime {
                    note(String(format: "크기를 바꾼 뒤 수동 박스 %.0fx%.0f → %.0fx%.0f", manual.box.width, manual.box.height, after.box.width, after.box.height))
                }
            }
            await snap(model, "manual-resized")
            // 1.5초 뒤에 수동 박스를 하나 더 두고 그 사이를 본다.
            let first = model.currentTime
            model.seek(to: first + 1.5)
            await pause(0.3)
            if let box = model.manualBoxes.last?.box {
                model.beginManualBox()
                model.addManualBox(PixelRect(x: box.x + 300, y: box.y, width: box.width, height: box.height))
            }
            model.seek(to: first + 0.75)
            await snap(model, "manual-tween-middle")
        }

        // 키보드 이동.
        model.seek(to: at - 2)
        await pause(0.3)
        var before = model.currentTime
        await key(.rightArrow)
        note(String(format: "→ 키: %.3f초 이동", model.currentTime - before))
        before = model.currentTime
        await key(.rightArrow, modifiers: .option)
        note(String(format: "⌥→ 키: %.3f초 이동", model.currentTime - before))
        before = model.currentTime
        await key(.leftArrow, modifiers: .option)
        note(String(format: "⌥← 키: %.3f초 이동", model.currentTime - before))
        before = model.currentTime
        await pause(1.0)
        before = model.currentTime
        await key(.rightArrow, modifiers: .shift)
        await pause(1.0)
        note(String(format: "⇧→ 키: %.4f초 이동(한 프레임은 %.4f초)", model.currentTime - before, 1 / max(model.metadata?.nominalFrameRate ?? 30, 1)))

        // 흰색 점선(크롭 영역)을 끌어 옮긴다.
        model.seek(to: at - 2)
        await pause(0.3)
        if let crop = model.currentCrop, let source = model.sourceSize {
            let manualBefore = model.manualBoxes.count
            // 흰색 점선을 끌어 놓았을 때와 같은 동작이다.
            model.moveCrop(dx: 200, dy: 0)
            await pause(0.3)
            note(String(format: "크롭을 200픽셀 옮긴 뒤: 수동 박스 %d → %d개, 크롭 x %.0f → %.0f", manualBefore, model.manualBoxes.count, crop.x, model.currentCrop?.x ?? -1))
            await snap(model, "crop-moved")
            model.moveCrop(dx: 10000, dy: 0)
            await pause(0.3)
            if let moved = model.currentCrop { note(String(format: "화면 밖으로 옮긴 뒤 크롭 오른쪽 끝 %.0f (원본 너비 %.0f)", moved.maxX, source.width)) }
            // 지우면 원래대로 돌아온다.
            if let manual = model.manualBoxAtCurrentTime { model.removeManualBox(manual) }
            await pause(0.3)
            note(String(format: "수동 박스를 지운 뒤 크롭 x %.0f, 수동 박스 %d개", model.currentCrop?.x ?? -1, model.manualBoxes.count))
        }

        // 타임라인 확대.
        model.timelineZoom = 32
        await snap(model, "timeline-zoom-32")
        model.timelineZoom = min(256, max(1, model.duration))
        await snap(model, "timeline-zoom-max")
        model.timelineZoom = 1

        // Inspector 설정.
        model.seek(to: at - 2)
        model.preset = .square
        model.reframing.framing = .upperBody
        model.reframing.deadZone = 0.1
        model.reframing.maximumPanSpeed = 1
        model.reframing.maximumZoomSpeed = 0.5
        await snap(model, "settings-square-upper")
        model.reframing.framing = .closeUp
        model.preset = .original
        await snap(model, "settings-original-closeup")
        model.preset = .shorts
        model.reframing.framing = .fullBody
        model.showsTrackingOverlay = false
        await snap(model, "overlay-off")
        model.showsTrackingOverlay = true

        await gestures(model, at: at - 2)

        // 내보내기.
        model.exportsTrackedOnly = true
        model.exportResolution = .p720
        model.exportMaximumFrameRate = 15
        let output = folder.appendingPathComponent("ui-export.mp4")
        model.export(to: output)
        await pause(1.0)
        await snap(model, "exporting")
        var exportWaited = 0.0
        while model.exportProgress != nil {
            await pause(0.3)
            exportWaited += 0.3
            // 오래 걸리면 어디서 기다리는지 적어 둔다.
            if exportWaited.truncatingRemainder(dividingBy: 60) < 0.3, exportWaited > 59 {
                note(String(format: "내보내기 %.0f초째, 진행률 %.0f%%: %@", exportWaited, (model.exportProgress ?? 0) * 100, ExportTrace.summary))
            }
        }
        note("내보내기: \(model.status)")
        await snap(model, "export-done")

        // 문서 저장과 다시 열기.
        let document = folder.appendingPathComponent("ui-test.fancam")
        model.saveDocument(to: document)
        let saved = (model.seeds.count, model.manualBoxes.count, model.trackedSpans.count)
        await model.open(document)
        await pause(1.0)
        note("문서 다시 열기: 지정 \(saved.0) → \(model.seeds.count), 수동 박스 \(saved.1) → \(model.manualBoxes.count), 구간 \(saved.2) → \(model.trackedSpans.count), 창 제목 \(model.windowTitle)")
        await snap(model, "document-reopened")

        // 구간을 골라 그 안에서 다시 지정하면 그 구간만 다시 추적한다(U-11).
        func spanText(_ spans: [ClosedRange<Double>]) -> String {
            spans.map { String(format: "%.2f~%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: " ")
        }
        model.selectSegment(at: at - 2)
        if let chosen = model.selectedSpan {
            let before = model.trackedSpans
            let seedsBefore = model.seeds.count
            let target = chosen.lowerBound + (chosen.upperBound - chosen.lowerBound) * 0.3
            model.seek(to: target)
            await pause(0.8)
            let reference = model.currentBox
            await model.detectPeople()
            let nearest = model.detections.min {
                abs($0.boundingBox.midX - (reference?.midX ?? 0)) < abs($1.boundingBox.midX - (reference?.midX ?? 0))
            }
            if let nearest {
                model.select(nearest)
                await pause(0.5)
                let started = model.analysisProgress != nil
                while model.analysisProgress != nil { await pause(0.2) }
                await pause(0.5)
                let outsideBefore = before.filter { $0.upperBound < chosen.lowerBound - 0.01 || $0.lowerBound > chosen.upperBound + 0.01 }
                let outsideAfter = model.trackedSpans.filter { $0.upperBound < chosen.lowerBound - 0.01 || $0.lowerBound > chosen.upperBound + 0.01 }
                let inside = model.trackedSpans.filter { $0.upperBound >= chosen.lowerBound - 0.01 && $0.lowerBound <= chosen.upperBound + 0.01 }
                note(String(format: "구간 다시 추적: 고른 구간 %.2f~%.2f, %.2f초에서 같은 사람을 다시 지정, 추적 시작 %@", chosen.lowerBound, chosen.upperBound, target, started ? "예" : "아니오"))
                note("구간 다시 추적: 그 구간의 결과 [\(spanText(inside))], 구간 밖 \(outsideBefore.count)개 → \(outsideAfter.count)개(\(outsideBefore == outsideAfter ? "그대로" : "바뀜")), 지정 \(seedsBefore) → \(model.seeds.count), 상태: \(model.status)")
                model.seek(to: target)
                await snap(model, "span-retracked")
            } else {
                note("구간 다시 추적: 인물을 찾지 못했다")
            }
            model.clearSelectedSpan()
        } else {
            note("구간 다시 추적: 구간을 고르지 못했다")
        }

        await timelineSpans(model)

        // 창 크기를 줄여도 상자가 인물 위에 있는지 본다.
        if let window {
            let frame = window.frame
            window.setFrame(NSRect(x: frame.minX, y: frame.maxY - 720, width: 1120, height: 720), display: true)
            model.seek(to: at - 2)
            await pause(1.0)
            note("창 크기를 \(Int(window.frame.width))x\(Int(window.frame.height))로 줄였다")
            await snap(model, "window-resized")
            window.setFrame(frame, display: true)
            await pause(0.5)
        }

        // 내보내기 취소.
        let cancelled = folder.appendingPathComponent("ui-export-cancelled.mp4")
        model.exportsTrackedOnly = false
        model.export(to: cancelled)
        await pause(4.0)
        let progress = model.exportProgress
        model.cancelExport()
        while model.exportProgress != nil { await pause(0.2) }
        await pause(1.0)
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.contains("ui-export-cancelled") }
        note(String(format: "내보내기 취소: 취소할 때 진행률 %.0f%%, 남은 파일 %d개, 상태: %@", (progress ?? -1) * 100, leftovers.count, model.status))
        await snap(model, "export-cancelled")

        // 추적 취소('여기서 멈춤'). 그때까지의 결과가 남아야 한다.
        model.reset()
        await pause(0.5)
        model.seek(to: at)
        await pause(0.5)
        await model.detectPeople()
        if model.detections.indices.contains(person) { model.select(model.detections[person]) }
        await pause(4.0)
        let wasRunning = model.analysisProgress != nil
        model.stopAnalysis()
        var waited = 0.0
        while model.analysisProgress != nil, waited < 20 { await pause(0.2); waited += 0.2 }
        note(String(format: "추적 취소: 취소 전 추적 중 %@, 취소 뒤 %.1f초 만에 멈춤, 남은 구간 %d개(%.1f초), 상태: %@", wasRunning ? "예" : "아니오", waited, model.trackedSpans.count, model.trackedSpans.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }, model.status))
        model.seek(to: at + 1)
        await snap(model, "analysis-cancelled")

        // 빠르게 움직이는 구간의 수동 박스 두 개(U-18에서 보고된 23.47초와 24.72초, 약 1040픽셀).
        // 크롭 점선이 보간한 상자를 따라가는지, 구간의 끝에서 크롭을 끌어 옮길 수 있는지 본다.
        model.seek(to: 23.47)
        await pause(0.8)
        model.addManualBox(PixelRect(x: 700, y: 700, width: 420, height: 1000))
        model.seek(to: 24.72)
        await pause(0.8)
        model.addManualBox(PixelRect(x: 1740, y: 700, width: 420, height: 1000))
        await pause(0.5)
        for time in [23.47, 23.80, 24.10, 24.40, 24.72] {
            model.seek(to: time)
            await pause(0.6)
            if let box = model.currentBox, let crop = model.currentCrop {
                note(String(format: "빠른 구간 %.2f초: 상자 중심 x %.0f, 크롭 중심 x %.0f, 차이 %.0f픽셀", model.currentTime, box.midX, crop.midX, crop.midX - box.midX))
            } else {
                note(String(format: "빠른 구간 %.2f초: 상자나 크롭이 없다", model.currentTime))
            }
            if time == 24.10 { await snap(model, "fast-move-middle") }
        }
        if let crop = model.currentCrop, let rect = videoRect(model.sourceSize ?? PixelSize(width: 1, height: 1)), let size = model.sourceSize {
            let scale = rect.width / size.width
            let startX: Double = rect.minX + (crop.midX + crop.width * 0.4) * scale
            let startY: Double = rect.minY + (crop.y + crop.height * 0.08) * scale
            let start = CGPoint(x: startX, y: startY)
            await drag(from: start, to: CGPoint(x: start.x + 60, y: start.y))
            await pause(0.6)
            let moved = model.currentCrop
            note(String(format: "빠른 구간의 끝(%.2f초)에서 크롭을 오른쪽으로 60포인트(%.0f픽셀) 끌었다: 크롭 x %.0f → %.0f", model.currentTime, 60 / scale, crop.x, moved?.x ?? -1))
            await snap(model, "fast-move-end-dragged")
        }

        await newDocumentFlow(model, video: video, folder: folder)

        try? log.joined(separator: "\n").write(to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        NSApplication.shared.terminate(nil)
    }

    /// 새 문서(⌘N) → 작업 폴더 지정 → 동영상 불러오기 → 임시 이름의 팬캠 문서 → 새 팬캠 시작 → 저장하며 이름 정하기.
    /// 이어서 MKV를 작업 폴더로 변환해 가져오며 진행률 표시를 본다.
    static func newDocumentFlow(_ model: AppModel, video: URL, folder: URL) async {
        let fileManager = FileManager.default
        func files(_ url: URL) -> String {
            ((try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []).sorted().joined(separator: ", ")
        }
        func provisional(_ url: URL) -> String {
            (try? FanCamProject.load(from: url)).map { "지정 \($0.analysis.seeds.count)곳, 임시 이름 \($0.isProvisional == true ? "예" : "아니오")" } ?? "읽지 못함"
        }
        let work = folder.appendingPathComponent("work-folder")
        try? fileManager.removeItem(at: work)

        // 1. 새 문서. ⌘N 키로 연다.
        await key("n", modifiers: .command)
        await pause(0.8)
        note("[새 문서] ⌘N: 영상 \(model.videoURL == nil ? "없음" : "남음"), 문서 \(model.documentURL == nil ? "없음" : "남음"), 창 제목 \(model.windowTitle), 상태: \(model.status)")
        await snap(model, "new-document")

        // 2. 작업 폴더. 폴더를 고르는 창은 다른 프로세스가 그리므로 고른 뒤의 동작부터 본다.
        model.chooseWorkFolder(work)
        await pause(0.6)
        note("[새 문서] 작업 폴더 지정: \(model.workFolder?.lastPathComponent ?? "없음")")
        await snap(model, "work-folder-chosen")

        // 3. 동영상 불러오기. 작업 폴더로 복사되고 임시 이름의 문서가 생긴다.
        let originalSize = (try? fileManager.attributesOfItem(atPath: video.path)[.size] as? NSNumber)?.int64Value ?? 0
        model.startWork(with: video)
        await pause(0.3)
        var waited = 0.0
        while model.isBusy || model.videoURL == nil, waited < 120 { await pause(0.2); waited += 0.2 }
        await pause(1.0)
        let first = model.documentURL
        note("[새 문서] 동영상 불러오기: 연 영상 \(model.videoURL?.path.replacingOccurrences(of: folder.path, with: "…") ?? "없음"), 원본 그대로 \(fileManager.fileExists(atPath: video.path) && ((try? fileManager.attributesOfItem(atPath: video.path)[.size] as? NSNumber)?.int64Value ?? -1) == originalSize ? "예" : "아니오")")
        note("[새 문서] 작업 폴더의 파일: \(files(work))")
        note("[새 문서] 문서 \(first?.lastPathComponent ?? "없음")(\(first.map(provisional) ?? "")), 창 제목 \(model.windowTitle), 지정 \(model.seeds.count)곳")
        await snap(model, "work-started")

        // 4. 작업 진행. 인물을 찾아 잠깐 추적하면 임시 문서에 바로 저장된다.
        let at = Double(ProcessInfo.processInfo.environment["FANCAM_UI_TEST_AT"] ?? "") ?? 64
        let person = Int(ProcessInfo.processInfo.environment["FANCAM_UI_TEST_PERSON"] ?? "") ?? 2
        model.seek(to: at)
        await pause(0.8)
        await model.detectPeople()
        if model.detections.indices.contains(person) { model.select(model.detections[person]) }
        await pause(4.0)
        model.stopAnalysis()
        while model.analysisProgress != nil { await pause(0.2) }
        await pause(0.8)
        note("[새 문서] 추적 뒤: 구간 \(model.autoSpans.count)개, 임시 문서 \(first.map(provisional) ?? "")")
        await snap(model, "work-tracked")

        // 5. 새 팬캠 시작. ⇧⌘N 키로 연다. 앞의 문서는 그대로 남고 빈 새 문서가 생긴다.
        await pause(1.1)
        await key("n", modifiers: [.command, .shift])
        await pause(1.0)
        let second = model.documentURL
        note("[새 팬캠] ⇧⌘N: 새 문서 \(second?.lastPathComponent ?? "없음")(\(second.map(provisional) ?? "")), 앞의 문서 \(first?.lastPathComponent ?? "없음")(\(first.map(provisional) ?? "")), 화면의 지정 \(model.seeds.count)곳·구간 \(model.autoSpans.count)개, 같은 영상 \(model.videoURL?.lastPathComponent ?? "없음")")
        note("[새 팬캠] 작업 폴더의 파일: \(files(work)), 창 제목 \(model.windowTitle)")
        await snap(model, "new-fancam")

        // 6. 저장하며 이름을 정한다. 이름을 묻는 창은 다른 프로세스가 그리므로 이름을 정한 뒤의 동작부터 본다.
        await model.detectPeople()
        if model.detections.indices.contains(0) { model.select(model.detections[0]) }
        await pause(3.0)
        model.stopAnalysis()
        while model.analysisProgress != nil { await pause(0.2) }
        await pause(0.5)
        let named = work.appendingPathComponent("둘째 팬캠.fancam")
        note("[새 팬캠] 저장할 때 제안하는 이름: \(model.suggestedDocumentURL?.lastPathComponent ?? "없음")")
        model.saveDocumentAs(named)
        await pause(0.6)
        note("[새 팬캠] 이름을 정해 저장: 문서 \(model.documentURL?.lastPathComponent ?? "없음")(\(provisional(named))), 임시 파일 \(second.map { fileManager.fileExists(atPath: $0.path) ? "남음" : "없어짐" } ?? "?"), 창 제목 \(model.windowTitle)")
        note("[새 팬캠] 작업 폴더의 파일: \(files(work))")
        await snap(model, "named-saved")

        // 7. 아무것도 하지 않은 임시 문서는 떠날 때 지운다.
        model.startNewFanCam()
        await pause(0.6)
        let untouched = model.documentURL
        model.newDocument()
        await pause(0.6)
        note("[새 문서] 손대지 않은 임시 문서 \(untouched?.lastPathComponent ?? "없음"): 새 문서로 떠난 뒤 \(untouched.map { fileManager.fileExists(atPath: $0.path) ? "남음" : "지워짐" } ?? "?")")

        // 8. MKV는 작업 폴더로 변환해 가져온다. 진행률 표시를 본다.
        if let path = ProcessInfo.processInfo.environment["FANCAM_UI_TEST_MKV"] {
            let mkvWork = folder.appendingPathComponent("work-folder-mkv")
            try? fileManager.removeItem(at: mkvWork)
            model.chooseWorkFolder(mkvWork)
            model.startWork(with: URL(fileURLWithPath: path))
            var seen: [Double] = []
            var snapped = false
            await pause(0.3)
            while model.importProgress != nil {
                if let value = model.importProgress, seen.last.map({ value - $0 >= 0.1 }) ?? true { seen.append(value) }
                if !snapped, (model.importProgress ?? 0) >= 0.3 {
                    snapped = true
                    note("[MKV] 가져오는 중: \(model.status)")
                    await snap(model, "import-progress")
                }
                await pause(0.2)
            }
            await pause(1.5)
            note("[MKV] 진행률 " + seen.map { String(format: "%.0f%%", $0 * 100) }.joined(separator: " → ") + ", 연 영상 \(model.videoURL?.lastPathComponent ?? "없음"), 문서 \(model.documentURL?.lastPathComponent ?? "없음")")
            note("[MKV] 작업 폴더의 파일: \(files(mkvWork)), 상태: \(model.status)")
            await snap(model, "import-done")
        }
    }

    /// 타임라인의 두 줄(수동, 자동 추적), 겹친 곳의 표시, 구간의 시작·끝 이동과 지우기를 마우스로 확인한다.
    static func timelineSpans(_ model: AppModel) async {
        func text(_ spans: [ClosedRange<Double>]) -> String {
            spans.map { String(format: "%.2f~%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: " ")
        }
        func click(_ name: String) async -> Bool {
            guard let frame = UITestState.shared.frames[name] else { return false }
            let point = CGPoint(x: frame.midX, y: frame.midY)
            await drag(from: point, to: point)
            await pause(0.5)
            return true
        }
        model.clearSelectedSpan()
        model.timelineZoom = 1
        await pause(0.5)
        note("[타임라인] 자동 추적 \(model.autoSpans.count)개 [\(text(model.autoSpans))]")
        note("[타임라인] 수동 구간 \(model.manualSpans.count)개 [\(text(model.manualSpans))], 수동 박스 \(model.manualBoxes.map { String(format: "%.2f", $0.timestamp.seconds) }.joined(separator: " "))")
        note("[타임라인] 수동 박스가 추적을 대신하는 곳 \(model.overriddenSpans.count)개 [\(text(model.overriddenSpans))]")
        await snap(model, "timeline-lanes")

        // 겹친 곳을 크게 본다.
        if let overlap = model.overriddenSpans.first {
            model.seek(to: (overlap.lowerBound + overlap.upperBound) / 2)
            await pause(0.5)
            model.zoomTimeline(by: 32)
            await pause(0.8)
            await snap(model, "timeline-overlap-zoomed")
            model.timelineZoom = 1
            await pause(0.5)
        }

        guard let timeline = UITestState.shared.frames["timeline"], model.duration > 0 else {
            note("[타임라인] 타임라인의 위치를 얻지 못했다")
            return
        }
        func point(_ seconds: Double, lower: Bool) -> CGPoint {
            CGPoint(x: timeline.minX + timeline.width * seconds / model.duration, y: timeline.minY + (lower ? timeline.height * 0.7 : 4))
        }
        // 마지막 자동 추적 구간을 클릭해 고른다.
        guard let target = model.autoSpans.last(where: { $0.upperBound - $0.lowerBound > 2 }) else {
            note("[타임라인] 고를 추적 구간이 없다")
            return
        }
        let middle = (target.lowerBound + target.upperBound) / 2
        await drag(from: point(middle, lower: true), to: point(middle, lower: true))
        await pause(0.6)
        let chosen = model.selectedSpan
        note(String(format: "[타임라인] %.2f초를 클릭: 고른 구간 %@, 종류 %@ (기대 %.2f~%.2f)", middle, chosen.map { text([$0]) } ?? "없음", String(describing: model.selectedSpanKind), target.lowerBound, target.upperBound))
        await snap(model, "span-selected")
        if await click("span-end") { note(String(format: "[타임라인] '끝' 버튼: %.2f초 (기대 %.2f초)", model.currentTime, target.upperBound)) }
        if await click("span-start") { note(String(format: "[타임라인] '시작' 버튼: %.2f초 (기대 %.2f초)", model.currentTime, target.lowerBound)) }

        // 지우기는 두 번 눌러야 한다. 먼저 취소해 본다.
        let before = (model.autoSpans, model.seeds.count, model.manualBoxes.count)
        if await click("span-delete") {
            await snap(model, "span-delete-confirm")
            let asked = UITestState.shared.frames["span-delete-confirm"] != nil
            _ = await click("span-delete-cancel")
            note("[타임라인] 지우기를 누른 뒤 취소: 확인 단계가 나옴 \(asked ? "예" : "아니오"), 구간 \(before.0.count)개 → \(model.autoSpans.count)개")
        }
        if await click("span-delete") {
            _ = await click("span-delete-confirm")
            await pause(0.5)
            let gone = !model.autoSpans.contains { $0.lowerBound < target.upperBound && $0.upperBound > target.lowerBound }
            note("[타임라인] 지우기 확인: 자동 추적 \(before.0.count)개 → \(model.autoSpans.count)개, 그 구간이 없어짐 \(gone ? "예" : "아니오"), 지정 \(before.1) → \(model.seeds.count), 수동 박스 \(before.2) → \(model.manualBoxes.count), 고른 구간 \(model.selectedSpan == nil ? "없음" : "남음")")
            note("[타임라인] 상태: \(model.status)")
            model.seek(to: middle)
            await snap(model, "span-deleted")
        }

        // 겹친 곳은 누른 줄에 따라 다른 구간이 골라진다. 아래 줄은 추적 구간, 위 줄은 수동 구간이다.
        if let overlap = model.overriddenSpans.first {
            let time = (overlap.lowerBound + overlap.upperBound) / 2
            await drag(from: point(time, lower: true), to: point(time, lower: true))
            await pause(0.5)
            note(String(format: "[타임라인] 겹친 곳 %.2f초의 아래 줄을 클릭: 고른 구간 %@, 종류 %@", time, model.selectedSpan.map { text([$0]) } ?? "없음", String(describing: model.selectedSpanKind)))
            await drag(from: point(time, lower: false), to: point(time, lower: false))
            await pause(0.5)
            note(String(format: "[타임라인] 겹친 곳 %.2f초의 위 줄을 클릭: 고른 구간 %@, 종류 %@", time, model.selectedSpan.map { text([$0]) } ?? "없음", String(describing: model.selectedSpanKind)))
            await snap(model, "span-overlap-selected")
            model.clearSelectedSpan()
        }

        // 추적 결과가 없는 곳에 수동 박스 셋을 놓아 수동 구간을 만든다.
        // 가운데 박스와 마지막 박스 사이를 골라 지우면 그 사이만 끊긴 구간(빨강)이 되고 수동 박스는 남는다.
        if let size = model.sourceSize {
            func failures() -> String {
                model.failures.filter { $0.span.end.seconds > 29 && $0.span.start.seconds < 37 }
                    .map { String(format: "%.2f~%.2f", $0.span.start.seconds, $0.span.end.seconds) }.joined(separator: " ")
            }
            func near(_ spans: [ClosedRange<Double>]) -> String { text(spans.filter { $0.upperBound > 29 && $0.lowerBound < 37 }) }
            let boxesBefore = model.manualBoxes.count
            for (time, x) in [(30.0, size.width * 0.3), (33.0, size.width * 0.5), (36.0, size.width * 0.4)] {
                model.seek(to: time)
                await pause(0.7)
                model.addManualBox(PixelRect(x: x, y: size.height * 0.3, width: size.width * 0.1, height: size.height * 0.45))
            }
            await pause(0.5)
            note("[수동 구간] 30, 33, 36초에 수동 박스: 수동 구간 [\(near(model.manualSpans))], 끊긴 구간 [\(failures())]")
            await drag(from: point(34.5, lower: false), to: point(34.5, lower: false))
            await pause(0.6)
            note("[수동 구간] 34.5초의 위 줄을 클릭: 고른 구간 \(model.selectedSpan.map { text([$0]) } ?? "없음"), 종류 \(String(describing: model.selectedSpanKind)) (기대 33~36)")
            await snap(model, "manual-span-selected")
            if await click("span-delete") {
                await snap(model, "manual-span-delete-confirm")
                _ = await click("span-delete-confirm")
                await pause(0.6)
                note("[수동 구간] 지우기: 수동 박스 \(boxesBefore + 3) → \(model.manualBoxes.count), 수동 구간 [\(near(model.manualSpans))], 끊긴 구간 [\(failures())]")
                note("[수동 구간] 상태: \(model.status)")
                model.seek(to: 34.5)
                await pause(0.6)
                note("[수동 구간] 34.5초: 추적 상자 \(model.currentBox == nil ? "없음" : "있음"), 끊긴 구간 안 \(model.isCurrentTimeInFailure ? "예" : "아니오"). 31.5초는 그대로 이어져 있는지 아래에서 본다")
                await snap(model, "manual-span-deleted")
                model.seek(to: 31.5)
                await pause(0.6)
                note("[수동 구간] 31.5초: 추적 상자 \(model.currentBox == nil ? "없음" : "있음")")
            }
            // 지운 구간(이제 빨강)을 누르면 끊긴 구간으로 골라진다.
            await drag(from: point(34.5, lower: true), to: point(34.5, lower: true))
            await pause(0.6)
            note("[수동 구간] 지운 곳을 클릭: 고른 구간 \(model.selectedSpan.map { text([$0]) } ?? "없음"), 종류 \(String(describing: model.selectedSpanKind))")
            // 지운 구간 안에 수동 박스를 다시 두면 이어진다.
            model.seek(to: 34.5)
            await pause(0.7)
            model.addManualBox(PixelRect(x: size.width * 0.45, y: size.height * 0.3, width: size.width * 0.1, height: size.height * 0.45))
            await pause(0.5)
            note("[수동 구간] 34.5초에 수동 박스를 다시 둠: 수동 구간 [\(near(model.manualSpans))], 끊긴 구간 [\(failures())]")
            // 뒷정리. 다음 단계에 영향을 주지 않게 여기서 만든 수동 박스를 지운다.
            for seed in model.manualBoxes where seed.timestamp.seconds > 29 && seed.timestamp.seconds < 37 { model.removeManualBox(seed) }
            await pause(0.4)
            note("[수동 구간] 뒷정리 뒤 수동 박스 \(model.manualBoxes.count)개(처음 \(boxesBefore)개)")
        }
        model.clearSelectedSpan()
        await blankSpans(model, point: { point($0, lower: $1) }, text: text)
    }

    /// 공백 시작과 공백 끝을 넣어 구간을 비우고, 골라서 지우면 되살아나는지 본다.
    private static func blankSpans(_ model: AppModel, point: (Double, Bool) -> CGPoint, text: ([ClosedRange<Double>]) -> String) async {
        guard let span = model.autoSpans.filter({ $0.upperBound - $0.lowerBound > 6 }).max(by: { $0.upperBound - $0.lowerBound < $1.upperBound - $1.lowerBound }) else {
            note("[공백] 6초가 넘는 추적 구간이 없어 건너뜀")
            return
        }
        let a = span.lowerBound + 2, b = span.lowerBound + 4
        func click(_ name: String) async -> Bool {
            guard let frame = UITestState.shared.frames[name] else { return false }
            let point = CGPoint(x: frame.midX, y: frame.midY)
            await drag(from: point, to: point)
            await pause(0.5)
            return true
        }
        func state() -> String { "공백 [\(text(model.blankSpans))], 추적 구간 [\(text(model.autoSpans.filter { $0.upperBound >= span.lowerBound - 0.01 && $0.lowerBound <= span.upperBound + 0.01 }))]" }
        func box(_ time: Double) async -> String {
            model.seek(to: time)
            await pause(0.6)
            return String(format: "%.2f초 추적 상자 %@", model.currentTime, model.currentBox == nil ? "없음" : "있음")
        }
        note(String(format: "[공백] 대상 추적 구간 %.2f~%.2f초, 처음: ", span.lowerBound, span.upperBound) + state())
        // 버튼으로 공백 시작과 끝을 넣는다.
        model.seek(to: a)
        await pause(0.7)
        let startClicked = await click("blank-start")
        await pause(0.5)
        note("[공백] 공백 시작 버튼(\(startClicked ? "누름" : "못 찾음")): 넣어 둔 시작 \(model.pendingBlankStart.map { String(format: "%.2f", $0) } ?? "없음"), 상태: \(model.status)")
        await snap(model, "blank-pending")
        model.seek(to: b)
        await pause(0.7)
        let endClicked = await click("blank-end")
        await pause(0.6)
        note("[공백] 공백 끝 버튼(\(endClicked ? "누름" : "못 찾음")): " + state())
        note("[공백] 상태: \(model.status)")
        let inside = await box((a + b) / 2)
        note("[공백] 안 \(inside), 추적된 곳으로 봄 \(model.isCurrentTimeTracked ? "예" : "아니오"), 끊긴 구간으로 봄 \(model.isCurrentTimeInFailure ? "예" : "아니오")")
        await snap(model, "blank-added")
        note("[공백] 앞 " + (await box(a - 1)) + ", 뒤 " + (await box(b + 1)))
        // 공백을 눌러 고르고 지우면 되살아난다.
        await drag(from: point((a + b) / 2, true), to: point((a + b) / 2, true))
        await pause(0.6)
        note("[공백] 공백을 클릭: 고른 구간 \(model.selectedSpan.map { text([$0]) } ?? "없음"), 종류 \(String(describing: model.selectedSpanKind))")
        await snap(model, "blank-selected")
        if await click("span-delete") {
            await snap(model, "blank-delete-confirm")
            _ = await click("span-delete-confirm")
            await pause(0.6)
            note("[공백] 공백 지우기: " + state())
            note("[공백] 지운 뒤 " + (await box((a + b) / 2)))
        } else {
            note("[공백] 지우기 버튼을 못 찾음")
        }
        // 키로 넣는다. [ 는 공백 시작, ] 는 공백 끝. 0.3초짜리 짧은 공백도 구간을 가른다.
        model.seek(to: a)
        await pause(0.6)
        await key("[")
        await pause(0.4)
        let pendingByKey = model.pendingBlankStart
        model.seek(to: a + 0.3)
        await pause(0.6)
        await key("]")
        await pause(0.6)
        note("[공백] 키 [ (넣어 둔 시작 \(pendingByKey.map { String(format: "%.2f", $0) } ?? "없음")), ] : " + state())
        note("[공백] 짧은 공백 안 " + (await box(a + 0.15)))
        // 공백 시작 없이 공백 끝만 넣으면 추적 구간의 처음부터 비운다.
        let pieceStart = model.autoSpans.first { $0.lowerBound > a + 0.2 && $0.lowerBound < a + 0.6 }?.lowerBound
        model.seek(to: b)
        await pause(0.6)
        _ = await click("blank-end")
        await pause(0.6)
        note(String(format: "[공백] 시작 없이 %.2f초에서 공백 끝(그 구간의 처음 %@): ", b, pieceStart.map { String(format: "%.2f", $0) } ?? "?") + state())
        note("[공백] 상태: \(model.status)")
        await snap(model, "blank-end-only")
        // 넣어 둔 시작을 거둔다.
        model.seek(to: b + 1)
        await pause(0.5)
        _ = await click("blank-start")
        await pause(0.4)
        let pendingBeforeCancel = model.pendingBlankStart != nil
        let cancelClicked = await click("blank-cancel")
        await pause(0.4)
        note("[공백] 거두기(\(cancelClicked ? "누름" : "못 찾음")): 넣어 둔 시작 \(pendingBeforeCancel ? "있음" : "없음") → \(model.pendingBlankStart == nil ? "없음" : "있음")")
        // 뒷정리. 공백을 모두 지워 처음 상태로 돌린다.
        while let blank = model.blankSpans.first {
            model.selectSegment(at: (blank.lowerBound + blank.upperBound) / 2, prefersManual: false)
            model.deleteSelectedSpan()
        }
        await pause(0.5)
        note("[공백] 뒷정리 뒤: " + state())
        model.clearSelectedSpan()
    }

    /// 원본 화면 안에서 영상이 실제로 차지하는 영역(SwiftUI 전역 좌표).
    static func videoRect(_ source: PixelSize) -> CGRect? {
        guard let frame = UITestState.shared.frames["source"] else { return nil }
        let scale = min(frame.width / source.width, frame.height / source.height)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        return CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// 창이 활성 상태가 아니어도(화면이 잠겨 있어도) 첫 클릭을 조작으로 받게 한다.
    static func acceptFirstMouse() {
        guard let view = window?.contentView else { return }
        let block: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
        var cls: AnyClass? = type(of: view)
        while let current = cls, current != NSObject.self {
            class_replaceMethod(current, #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(block), "B@:@")
            if current == NSView.self { break }
            cls = class_getSuperclass(current)
        }
    }

    /// 창 서버가 가진 이 창의 그림. 자기 창은 화면 기록 권한 없이 받을 수 있다.
    static func windowServerImage() -> CGImage? {
        guard let window, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        typealias Function = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let function = unsafeBitCast(symbol, to: Function.self)
        // 이 창만(1 << 3), 테두리 없이(1 << 0) 원래 해상도로.
        return function(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
    }

    static func saveWindowServerImage(_ name: String) -> Bool {
        guard let image = windowServerImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        try? data.write(to: folder.appendingPathComponent(name + "-window.png"))
        return true
    }

    private static var mouseMonitor: Any?
    private static var seenMouseEvents = 0

    /// SwiftUI 전역 좌표의 두 점 사이를 마우스로 끈다. 같은 점이면 클릭이다.
    static func drag(from: CGPoint, to: CGPoint) async {
        guard let window, let view = window.contentView else { return }
        func location(_ point: CGPoint) -> NSPoint {
            view.convert(NSPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y), to: nil)
        }
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location(point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            NSApplication.shared.sendEvent(event)
        }
        send(.leftMouseDown, from)
        await pause(0.05)
        let steps = from == to ? 0 : 8
        for step in 0..<steps {
            let t = CGFloat(step + 1) / CGFloat(steps)
            send(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            await pause(0.03)
        }
        send(.leftMouseUp, to)
        await pause(0.4)
    }

    /// 마우스와 키보드 입력으로 조작해 본다.
    static func gestures(_ model: AppModel, at time: Double) async {
        guard let source = model.sourceSize else { return }
        func click(_ point: CGPoint) async { await drag(from: point, to: point) }
        func viewPoint(_ x: Double, _ y: Double) -> CGPoint {
            let rect = videoRect(source) ?? .zero
            let scale = rect.width / source.width
            return CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale)
        }
        let scale = (videoRect(source)?.width ?? 1) / source.width

        // 1. 흰색 점선(크롭)을 끌어 옮긴다. Dead Zone은 켜 둔 채로 한다. 정한 자리가 그대로 반영되어야 한다.
        model.reframing.deadZone = 0.1
        model.reframing.maximumPanSpeed = nil
        model.reframing.maximumZoomSpeed = nil
        model.seek(to: time)
        await pause(0.4)
        if let crop = model.currentCrop {
            // 추적 상자 안쪽인 크롭 한가운데에서 끌기 시작한다.
            let start = viewPoint(crop.midX, crop.midY)
            let before = model.manualBoxes.count
            await drag(from: start, to: CGPoint(x: start.x + 40, y: start.y))
            note(String(format: "[마우스] 크롭을 40포인트(%.0f픽셀) 끌었다: 수동 박스 %d → %d개, 크롭 x %.0f → %.0f", 40 / scale, before, model.manualBoxes.count, crop.x, model.currentCrop?.x ?? -1))
            // 화면 밖으로 끈다.
            if let moved = model.currentCrop {
                let from = viewPoint(moved.midX, moved.y + moved.height * 0.97)
                model.isEditingManualBox = false
                await drag(from: from, to: CGPoint(x: from.x + 3000, y: from.y))
                note(String(format: "[마우스] 크롭을 화면 밖으로 끌었다: 오른쪽 끝 %.0f (원본 너비 %.0f)", model.currentCrop?.maxX ?? -1, source.width))
            }
        }
        // 2. 수동 박스를 클릭해 고른다.
        if let manual = model.manualBoxAtCurrentTime {
            await click(viewPoint(manual.box.midX, manual.box.y + manual.box.height * 0.3))
            note("[마우스] 수동 박스 클릭: 편집 상태 \(model.isEditingManualBox)")
            await snap(model, "mouse-edit")
            // 3. 오른쪽 아래 점을 끌어 키운다.
            await drag(from: viewPoint(manual.box.maxX, manual.box.maxY), to: CGPoint(x: viewPoint(manual.box.maxX, manual.box.maxY).x - 30, y: viewPoint(manual.box.maxX, manual.box.maxY).y - 20))
            if let after = model.manualBoxAtCurrentTime {
                note(String(format: "[마우스] 오른쪽 아래 점을 (-30,-20)포인트 끌었다: %.0fx%.0f → %.0fx%.0f (기대 %.0fx%.0f)", manual.box.width, manual.box.height, after.box.width, after.box.height, manual.box.width - 30 / scale, manual.box.height - 20 / scale))
            }
        }
        // 4. 가운데 점을 끌어 옮긴다.
        if let manual = model.manualBoxAtCurrentTime {
            if !model.isEditingManualBox { await click(viewPoint(manual.box.midX, manual.box.y + manual.box.height * 0.3)) }
            let center = viewPoint(manual.box.midX, manual.box.midY)
            await drag(from: center, to: CGPoint(x: center.x - 25, y: center.y))
            if let after = model.manualBoxAtCurrentTime {
                note(String(format: "[마우스] 가운데 점을 -25포인트 끌었다: x %.0f → %.0f (기대 %.0f), 크기 %.0fx%.0f 그대로 %@", manual.box.x, after.box.x, manual.box.x - 25 / scale, after.box.width, after.box.height, abs(after.box.width - manual.box.width) < 1 ? "예" : "아니오"))
            }
            await snap(model, "mouse-moved")
        }
        // 5. 휴지통을 눌러 지운다.
        if let manual = model.manualBoxAtCurrentTime {
            let corner = viewPoint(manual.box.maxX, manual.box.y)
            let before = model.manualBoxes.count
            await click(CGPoint(x: corner.x + 6 + 12, y: corner.y - 24 + 12))
            note("[마우스] 휴지통 클릭: 수동 박스 \(before) → \(model.manualBoxes.count)개")
            if let left = model.manualBoxAtCurrentTime { model.removeManualBox(left) }
        }
        // 6. 끊긴 구간에서 끌어 수동 박스를 그린다.
        if let failure = model.failures.first(where: { failure in failure.span.duration > 2 && !model.manualBoxes.contains { box in abs(box.timestamp.seconds - failure.span.start.seconds) < 2 } }) {
            model.seek(to: failure.span.start.seconds + 0.5)
            await pause(0.4)
            model.beginManualBox()
            await pause(0.5)
            let before = model.manualBoxes.count
            // 주황색 점선(마지막 추적 상자) 안에서 끌기 시작한다.
            let last = model.lastTrackedBox
            let from = last.map { viewPoint($0.x + $0.width * 0.2, $0.y + $0.height * 0.2) } ?? viewPoint(source.width * 0.45, source.height * 0.4)
            await drag(from: from, to: CGPoint(x: from.x + 60, y: from.y + 150))
            let drawn = model.manualBoxAtCurrentTime?.box
            note(String(format: "[마우스] 끊긴 구간 %.2f초에서 60x150포인트를 끌어 그렸다: 수동 박스 %d → %d개, 박스 %.0fx%.0f (끈 크기 %.0fx%.0f), 아래 끝 %.0f (원본 높이 %.0f)", model.currentTime, before, model.manualBoxes.count, drawn?.width ?? 0, drawn?.height ?? 0, 60 / scale, 150 / scale, drawn?.maxY ?? -1, source.height))
            await snap(model, "mouse-drawn")
            if let manual = model.manualBoxAtCurrentTime { model.removeManualBox(manual) }
            // 주황색 점선 안을 클릭하면 그 상자를 그대로 쓴다.
            model.seek(to: failure.span.start.seconds + 1.0)
            await pause(0.4)
            model.beginManualBox()
            await pause(0.5)
            if let last = model.lastTrackedBox {
                await click(viewPoint(last.midX, last.midY))
                let used = model.manualBoxAtCurrentTime?.box
                note(String(format: "[마우스] 주황색 점선 클릭: 수동 박스 %.0f,%.0f %.0fx%.0f (마지막 추적 상자 %.0f,%.0f %.0fx%.0f)", used?.x ?? -1, used?.y ?? -1, used?.width ?? 0, used?.height ?? 0, last.x, last.y, last.width, last.height))
                if let manual = model.manualBoxAtCurrentTime { model.removeManualBox(manual) }
            }
        }
        // 7. 타임라인을 클릭하고 끈다.
        if let timeline = UITestState.shared.frames["timeline"] {
            model.timelineZoom = 1
            await pause(0.3)
            await click(CGPoint(x: timeline.minX + timeline.width * 0.3, y: timeline.midY))
            note(String(format: "[마우스] 타임라인 30%% 지점 클릭: %.2f초 (기대 %.2f초)", model.currentTime, model.duration * 0.3))
            await drag(from: CGPoint(x: timeline.minX + timeline.width * 0.3, y: timeline.midY), to: CGPoint(x: timeline.minX + timeline.width * 0.4, y: timeline.midY))
            note(String(format: "[마우스] 타임라인을 40%% 지점까지 끌었다: %.2f초 (기대 %.2f초)", model.currentTime, model.duration * 0.4))
        }
        // 8. 메뉴 단축키로 타임라인을 확대한다.
        await key("=", modifiers: .command)
        await key("=", modifiers: .command)
        let zoomed = model.timelineZoom
        await key("-", modifiers: .command)
        let reduced = model.timelineZoom
        await key("0", modifiers: .command)
        await key("=", modifiers: .command)
        await key("=", modifiers: .command)
        await key("=", modifiers: .command)
        await snap(model, "key-zoom")
        let zoomedAgain = model.timelineZoom
        await key("0", modifiers: .command)
        note(String(format: "[키] ⌘= 두 번: ×%.0f, ⌘-: ×%.0f, ⌘0: ×%.0f, ⌘= 세 번: ×%.0f, ⌘0: ×%.0f", zoomed, reduced, 1.0, zoomedAgain, model.timelineZoom))
        // 8-1. 트랙패드 핀치로 타임라인을 확대한다.
        // 확대 동작과 SwiftUI 메뉴는 앱이 맨 앞에 있을 때만 듣는다. 이 두 단계 동안만 앱을 앞으로 가져왔다가 되돌린다.
        let frontBefore = NSWorkspace.shared.frontmostApplication
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        await pause(0.8)
        note("[앞으로] 앱이 맨 앞 \(NSApplication.shared.isActive ? "예" : "아니오"), 키 창 \(window?.isKeyWindow == true ? "예" : "아니오")")
        if let timeline = UITestState.shared.frames["timeline"], let window {
            let center = CGPoint(x: timeline.midX, y: timeline.midY)
            let before = model.timelineZoom
            // 확대 동작은 포인터가 있는 곳의 뷰가 받는다. 포인터를 타임라인 위로 옮겼다가 끝나면 되돌린다.
            let pointerBefore = CGEvent(source: nil)?.location
            if let view = window.contentView, let screen = NSScreen.screens.first {
                let inWindow = view.convert(NSPoint(x: center.x, y: view.isFlipped ? center.y : view.bounds.height - center.y), to: nil)
                let onScreen = window.convertPoint(toScreen: inWindow)
                CGWarpMouseCursorPosition(CGPoint(x: onScreen.x, y: screen.frame.height - onScreen.y))
                await pause(0.4)
            }
            defer { if let pointerBefore { CGWarpMouseCursorPosition(pointerBefore) } }
            for (magnification, phase) in [(0.0, Int64(1)), (0.5, 2), (0.5, 2), (0.5, 2), (0.0, 4)] {
                if let event = magnify(at: center, magnification: magnification, phase: phase) { window.sendEvent(event) }
                await pause(0.1)
            }
            await pause(0.4)
            let widened = model.timelineZoom
            note(String(format: "[핀치] 타임라인 위에서 벌렸다(0.5씩 세 번): ×%.2f → ×%.2f", before, widened))
            await snap(model, "pinch-zoom")
            for (magnification, phase) in [(0.0, Int64(1)), (-0.3, 2), (-0.3, 2), (0.0, 4)] {
                if let event = magnify(at: center, magnification: magnification, phase: phase) { window.sendEvent(event) }
                await pause(0.1)
            }
            await pause(0.4)
            note(String(format: "[핀치] 오므렸다(-0.3씩 두 번): ×%.2f → ×%.2f", widened, model.timelineZoom))
            model.timelineZoom = 1
        }
        // 9. 재생.
        model.seek(to: time - 3)
        await pause(0.5)
        if let play = UITestState.shared.frames["play"] {
            var before = model.currentTime
            await click(CGPoint(x: play.midX, y: play.midY))
            await pause(1.5)
            note(String(format: "[마우스] 재생 버튼 클릭: 재생 중 %@, 약 1.9초 동안 %.2f초 진행", model.isPlaying ? "예" : "아니오", model.currentTime - before))
            await snap(model, "playing")
            let box1 = model.currentBox
            await pause(1.0)
            note(String(format: "[재생] 1초쯤 뒤 추적 상자 x %.0f → %.0f, 크롭 x %.0f", box1?.x ?? -1, model.currentBox?.x ?? -1, model.currentCrop?.x ?? -1))
            await click(CGPoint(x: play.midX, y: play.midY))
            before = model.currentTime
            await pause(0.8)
            note(String(format: "[마우스] 다시 클릭: 재생 중 %@, 그 뒤 0.8초 동안 %.2f초 진행", model.isPlaying ? "예" : "아니오", model.currentTime - before))
            await key(" ")
            await pause(0.8)
            note("[키] 스페이스: 재생 중 \(model.isPlaying)")
            if model.isPlaying { await key(" "); note("[키] 스페이스 다시: 재생 중 \(model.isPlaying)") }
        }
        // 10. 추적된 구간만 재생.
        if let failure = model.failures.first(where: { $0.span.duration > 2 }) {
            model.playsTrackedOnly = true
            model.seek(to: failure.span.start.seconds - 0.5)
            await pause(0.5)
            model.togglePlay()
            await pause(2.0)
            note(String(format: "[재생] 추적된 구간만: 끊긴 구간 %.2f~%.2f초 앞 0.5초에서 2초 재생 → %.2f초 (구간을 건너뛰었으면 %.2f초보다 뒤)", failure.span.start.seconds, failure.span.end.seconds, model.currentTime, failure.span.end.seconds))
            if model.isPlaying { model.togglePlay() }
            model.playsTrackedOnly = false
        }
        // 11. 메뉴와 Inspector의 컨트롤. SwiftUI 메뉴는 앱이 맨 앞에 있고 창이 키 창일 때만 켜진다.
        if !NSApplication.shared.isActive {
            NSApplication.shared.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            await pause(0.8)
        }
        defer { if let frontBefore, frontBefore != .current { frontBefore.activate() } }
        model.seek(to: time)
        await pause(0.3)
        if let menu = NSApplication.shared.mainMenu?.items.first(where: { $0.title == "타임라인" })?.submenu {
            menu.update()
            note("[메뉴] 타임라인: " + menu.items.map { "\($0.title) ⌘\($0.keyEquivalent) \($0.isEnabled ? "활성" : "비활성")" }.joined(separator: ", "))
            func choose(_ title: String) async {
                menu.update()
                if let index = menu.items.firstIndex(where: { $0.title == title }) { menu.performActionForItem(at: index) }
                await pause(0.4)
            }
            await choose("확대"); await choose("확대")
            let menuZoomed = model.timelineZoom
            menu.update()
            let whileZoomed = menu.items.map { "\($0.title) \($0.isEnabled ? "활성" : "비활성")" }.joined(separator: ", ")
            await choose("축소")
            let menuReduced = model.timelineZoom
            await choose("전체 보기")
            menu.update()
            note(String(format: "[메뉴] 확대 두 번: ×%.0f (%@), 축소: ×%.0f, 전체 보기: ×%.0f (%@)", menuZoomed, whileZoomed, menuReduced, model.timelineZoom, menu.items.map { "\($0.title) \($0.isEnabled ? "활성" : "비활성")" }.joined(separator: ", ")))
        } else {
            note("[메뉴] 타임라인 메뉴가 없다: " + (NSApplication.shared.mainMenu?.items.map(\.title).joined(separator: ", ") ?? "메뉴 없음"))
        }
        func press(_ control: NSView, fraction: CGFloat = 0.5) async {
            guard let window else { return }
            let inner = NSPoint(x: control.bounds.minX + control.bounds.width * fraction, y: control.bounds.midY)
            let location = control.convert(inner, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                    NSApplication.shared.postEvent(event, atStart: false)
                }
            }
            await pause(0.6)
        }
        let controls = inspectorControls()
        note("[Inspector] 그룹형 Form 안의 컨트롤: " + controls.map { "\(type(of: $0)) \(Int($0.convert($0.bounds, to: nil).minX)),\(Int($0.convert($0.bounds, to: nil).minY)) \(Int($0.bounds.width))x\(Int($0.bounds.height))" }.joined(separator: " | "))
        let sliders = controls.filter { $0 is NSSlider }
        let switches = controls.filter { $0 is NSSwitch || ($0 is NSButton && !($0 is NSPopUpButton) && $0.bounds.width < 60) }
        let popups = controls.filter { $0 is NSPopUpButton }
        note("[Inspector] 선택 상자 \(popups.count)개, 스위치·체크박스 \(switches.count)개, 슬라이더 \(sliders.count)개")
        // 위에서부터: 인물에 맞춰 자르기, Look-ahead, 이동 속도 제한, 확대 속도 제한, 추적된 구간만 내보내기, 추적 상자 표시, 추적된 구간만 재생.
        if switches.count >= 5 {
            var before = model.reframing.usesLookAhead
            // 스위치는 누른 뒤 놓을 때까지 직접 이벤트를 기다리므로, 만든 이벤트로는 될 때와 안 될 때가 있다. 컨트롤의 클릭 수행으로 누른다.
            switches[1].performClick(nil)
            await pause(0.5)
            note("[마우스] Look-ahead 스위치 클릭: \(before) → \(model.reframing.usesLookAhead)")
            if model.reframing.usesLookAhead != before { switches[1].performClick(nil); await pause(0.5) }
            before = model.exportsTrackedOnly
            switches[4].performClick(nil)
            await pause(0.5)
            note("[마우스] 추적된 구간만 내보내기 스위치 클릭: \(before) → \(model.exportsTrackedOnly)")
        }
        // 위에서부터: 여백, 안정화, Dead Zone.
        if sliders.count >= 3 {
            let before = model.reframing.deadZone
            await press(sliders[2], fraction: 0.5)
            note(String(format: "[마우스] Dead Zone 슬라이더 가운데 클릭: %.3f → %.3f (범위 0~0.3)", before, model.reframing.deadZone))
        }
        await pause(0.5)
        note("[Inspector] 스위치 상태(위에서부터): " + switches.map { ($0 as? NSSwitch).map { $0.state == .on ? "켜짐" : "꺼짐" } ?? (($0 as? NSButton)?.state == .on ? "켜짐" : "꺼짐") }.joined(separator: ", ")
            + " / 모델: 인물 \(model.reframing.personMargin != nil), Look-ahead \(model.reframing.usesLookAhead), 이동 제한 \(model.reframing.maximumPanSpeed != nil), 확대 제한 \(model.reframing.maximumZoomSpeed != nil), 내보내기 \(model.exportsTrackedOnly), 표시 \(model.showsTrackingOverlay), 재생 \(model.playsTrackedOnly)")
        for control in controls { control.needsDisplay = true; control.layer?.setNeedsDisplay(); control.displayIfNeeded() }
        await snap(model, "inspector-controls")
        model.reframing.deadZone = 0
        model.exportsTrackedOnly = false
    }

    /// Inspector(가장 큰 스크롤 뷰) 안의 AppKit 컨트롤을 위에서 아래 순서로 돌려준다.
    static func inspectorControls() -> [NSControl] {
        guard let root = window?.contentView?.superview ?? window?.contentView else { return [] }
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
        }
        func controls(in view: NSView) -> [NSControl] {
            if let control = view as? NSControl, !(view is NSScroller), !(view is NSTextField) { return [control] }
            return view.subviews.flatMap(controls(in:))
        }
        guard let scroll = scrollViews(in: root).max(by: { $0.frame.height < $1.frame.height }) else { return [] }
        return controls(in: scroll).sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// 트랙패드로 벌리는 동작(확대) 이벤트를 만든다. 공개된 방법이 없어 CGEvent의 필드를 직접 채우고,
    /// 그렇게 만든 이벤트에는 창 정보가 없으므로 창과 위치를 돌려주는 하위 클래스로 감싼다.
    static func magnify(at point: CGPoint, magnification: Double, phase: Int64) -> NSEvent? {
        guard let window, let view = window.contentView, let event = CGEvent(source: nil) else { return nil }
        let inWindow = view.convert(NSPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y), to: nil)
        event.type = CGEventType(rawValue: 29)!  // NSEventTypeGesture
        event.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)  // 동작 종류: 확대
        event.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)  // 단계: 1 시작, 2 진행, 4 끝
        event.setDoubleValueField(CGEventField(rawValue: 113)!, value: magnification)
        guard let base = NSEvent(cgEvent: event) else { return nil }
        return MagnifyEvent(base: base, window: window, location: inWindow)
    }

    private static func note(_ text: String) {
        log.append(text)
        try? log.joined(separator: "\n").write(to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private static var window: NSWindow? {
        NSApplication.shared.windows.first { $0.isVisible && $0.contentView != nil && $0.title != "결과 미리보기" }
    }

    /// 현재 프레임을 정지 이미지로 만들어 영상 자리에 놓고, 창 전체를 PNG로 저장한다.
    private static func snap(_ model: AppModel, _ name: String) async {
        if let url = model.videoURL {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            generator.maximumSize = CGSize(width: 1920, height: 1920)
            let time = CMTime(seconds: model.currentTime, preferredTimescale: 60000)
            if let image = try? await generator.image(at: time).image {
                UITestState.shared.still = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            }
        }
        await pause(0.5)
        index += 1
        let label = String(format: "%02d-%@", index, name)
        guard let window, let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            note("\(label): 창을 찾지 못했다")
            return
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // 반투명 재질은 그려지지 않아 투명하게 남는다. 창 배경색 위에 올려 저장한다.
        let flattened = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide, pixelsHigh: bitmap.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        if let flattened, let context = NSGraphicsContext(bitmapImageRep: flattened) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let whole = NSRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
            NSColor.windowBackgroundColor.setFill()
            whole.fill()
            bitmap.draw(in: whole, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        if let data = (flattened ?? bitmap).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) {
            try? data.write(to: folder.appendingPathComponent(label + ".jpg"))
        }
        // Inspector(그룹형 Form)는 창 그림에 나오지 않는다. 그 스크롤 뷰의 문서 뷰를 직접 그린다.
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
        }
        if let document = scrollViews(in: view).max(by: { $0.frame.height < $1.frame.height })?.documentView,
           let rep = document.bitmapImageRepForCachingDisplay(in: document.bounds) {
            document.cacheDisplay(in: document.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: folder.appendingPathComponent(label + "-inspector.png"))
            }
        }
        note(String(
            format: "%@ | %.3f초 | 추적 상자 %@ | 크롭 %@ | 상태: %@", label, model.currentTime,
            model.currentBox.map { String(format: "%.0f,%.0f %.0fx%.0f", $0.x, $0.y, $0.width, $0.height) } ?? "없음",
            model.currentCrop.map { String(format: "%.0f,%.0f %.0fx%.0f", $0.x, $0.y, $0.width, $0.height) } ?? "없음", model.status))
    }

    private static func key(_ key: KeyEquivalent, modifiers: NSEvent.ModifierFlags = []) async {
        guard let window else { return }
        var characters = String(key.character)
        let code: UInt16
        switch key {
        case .rightArrow: code = 124; characters = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case .leftArrow: code = 123; characters = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        default: code = ["m": 46, "=": 24, "-": 27, "0": 29, " ": 49, "n": 45, "[": 33, "]": 30][key.character] ?? 0
        }
        var flags = modifiers
        if code == 123 || code == 124 { flags.insert([.function, .numericPad]) }
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code) else { return }
        // 앱의 보통 경로로 보낸다. 키 입력 감시, 메뉴, 창의 단축키가 차례로 본다.
        NSApplication.shared.sendEvent(event)
        await pause(0.4)
    }
}

/// 창과 위치를 가진 확대 동작 이벤트. 검증 모드에서만 쓴다.
private final class MagnifyEvent: NSEvent {
    private let base: NSEvent
    private let targetWindow: NSWindow
    private let location: NSPoint

    init(base: NSEvent, window: NSWindow, location: NSPoint) {
        self.base = base
        self.targetWindow = window
        self.location = location
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override var type: NSEvent.EventType { .magnify }
    override var window: NSWindow? { targetWindow }
    override var windowNumber: Int { targetWindow.windowNumber }
    override var locationInWindow: NSPoint { location }
    override var magnification: CGFloat { base.magnification }
    override var phase: NSEvent.Phase { base.phase }
    override var momentumPhase: NSEvent.Phase { [] }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var cgEvent: CGEvent? { base.cgEvent }
    override var subtype: NSEvent.EventSubtype { base.subtype }
}
