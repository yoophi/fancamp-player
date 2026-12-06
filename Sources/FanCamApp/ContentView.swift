import AppKit
import FanCamCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                SourceView(model: model)
                    .uiTestFrame("source")
                    .frame(minWidth: 520)
                PreviewView(model: model)
                    .frame(minWidth: 240, idealWidth: 320)
                InspectorView(model: model)
                    .formStyle(.grouped)
                    .frame(width: 290)
            }
            Divider()
            TransportView(model: model)
            SpanInfoBar(model: model)
            Divider()
            StatusBar(model: model)
        }
        .toolbar {
            ToolbarItemGroup {
                Button("새 문서", systemImage: "doc.badge.plus") { model.newDocument() }
                    .disabled(model.isBusy)
                    .help("지금 작업을 닫고 새 영상으로 시작합니다. 작업 폴더를 정하고 동영상을 불러옵니다 (⌘N)")
                Button("새 팬캠", systemImage: "plus.rectangle.on.rectangle") { model.startNewFanCam() }
                    .disabled(model.videoURL == nil || model.isBusy)
                    .help("이 영상으로 새 팬캠을 시작합니다. 지금 문서는 저장해 두고, 작업 폴더에 임시 이름의 새 문서를 만듭니다 (⇧⌘N)")
                Button("열기", systemImage: "folder") { DocumentPanels.open(model) }
                    .disabled(model.isBusy)
                    .help("영상이나 팬캠 편집 문서(.fancam)를 엽니다. MKV는 MP4로 변환해 가져옵니다 (⌘O)")
                Button("문서 저장", systemImage: "square.and.arrow.down") { DocumentPanels.save(model) }
                    .disabled(model.videoURL == nil || model.isBusy)
                    .help("지정, 추적 결과, 수동 박스, 화면 설정을 팬캠 편집 문서로 저장합니다 (⌘S)")
                Button("인물 찾기", systemImage: "person.crop.rectangle") { Task { await model.detectPeople() } }
                    .disabled(model.videoURL == nil || model.isBusy || model.isDetecting)
                    .help("현재 프레임에서 인물을 찾아 고를 수 있게 합니다")
                Button("수동 박스", systemImage: "hand.draw") { model.beginManualBox() }
                    .disabled(model.videoURL == nil || model.isBusy)
                    .help("이 프레임에 수동 박스를 둡니다. 추적 상자가 있으면 그 자리에 만들어 바로 옮기거나 크기를 바꿀 수 있고, 없으면 직접 그립니다 (M)")
                Button("미리보기 창", systemImage: "macwindow.on.rectangle") { openWindow(id: PreviewWindow.id) }
                    .help("결과 미리보기를 새 창에서 봅니다")
                Button("내보내기", systemImage: "square.and.arrow.up") { savePanel() }
                    .disabled(model.cropPath == nil || model.isBusy)
            }
        }
        .navigationTitle(model.windowTitle)
        .onAppear { ArrowKeyNavigation.install(model) }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            Task { await model.open(url) }
            return true
        }
    }

    private func savePanel() {
        guard let source = model.videoURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-fancam.mp4"
        if panel.runModal() == .OK, let url = panel.url {
            model.export(to: url)
        }
    }
}

/// 원본 영상과 그 위의 박스들.
private struct SourceView: View {
    let model: AppModel
    /// 직접 그리는 중인 박스(뷰 좌표).
    @State private var drawn: CGRect?
    /// 수동 박스를 골라 크기를 바꾸는 중인지.
    private var isEditingManual: Bool { model.isEditingManualBox }
    /// 점을 끄는 중의 수동 박스(뷰 좌표).
    @State private var manualEdit: CGRect?

    /// 점 하나를 끌었을 때의 사각형. 열과 행은 0(왼쪽·위), 1(가운데), 2(오른쪽·아래)다. 한가운데 점은 전체를 옮긴다.
    private static func resized(_ rect: CGRect, column: Int, row: Int, by translation: CGSize) -> CGRect {
        if column == 1, row == 1 { return rect.offsetBy(dx: translation.width, dy: translation.height) }
        let minimum: CGFloat = 12
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        if column == 0 { minX = min(minX + translation.width, maxX - minimum) }
        if column == 2 { maxX = max(maxX + translation.width, minX + minimum) }
        if row == 0 { minY = min(minY + translation.height, maxY - minimum) }
        if row == 2 { maxY = max(maxY + translation.height, minY + minimum) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 크롭 영역을 끄는 중의 이동량(뷰 좌표).
    @State private var cropDrag: CGSize?

    var body: some View {
        ZStack {
            VideoSurface(player: model.player)
            if let sourceSize = model.sourceSize {
                GeometryReader { geometry in
                    let viewSize = PixelSize(width: geometry.size.width, height: geometry.size.height)
                    let rect = { (box: PixelRect) -> CGRect in
                        // 영상은 비율을 유지한 채 뷰 안에 들어가므로 여백(레터박스)을 고려해 좌표를 옮긴다.
                        let converted = CoordinateConverter.viewRect(fromSource: box, sourceSize: sourceSize, viewSize: viewSize)
                        return CGRect(x: converted.x, y: converted.y, width: converted.width, height: converted.height)
                    }
                    ZStack(alignment: .topLeading) {
                        if model.isPickingTarget || model.isDrawingManualBox {
                            // 검출되지 않은 사람은 끌어서 박스를 그려 지정한다.
                            // 수동 박스를 그리는 상태에서는 화면을 희게 덮어 보통 상태와 구분한다.
                            (model.isDrawingManualBox ? Color.white.opacity(0.22) : Color.clear).contentShape(Rectangle())
                                .overlay(alignment: .top) {
                                    if model.isDrawingManualBox {
                                        Label("수동 박스 그리기 — 대상 위에서 끌어 박스를 그리세요", systemImage: "hand.draw")
                                            .font(.callout.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                                            .background(.blue.opacity(0.9), in: Capsule())
                                            .foregroundStyle(.white).padding(10)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .gesture(DragGesture(minimumDistance: 8)
                                    .onChanged { drawn = CGRect(
                                        x: min($0.startLocation.x, $0.location.x), y: min($0.startLocation.y, $0.location.y),
                                        width: abs($0.location.x - $0.startLocation.x), height: abs($0.location.y - $0.startLocation.y)) }
                                    .onEnded { _ in
                                        if let drawn, drawn.width > 12, drawn.height > 12 {
                                            let fit = CoordinateConverter.AspectFit(sourceSize: sourceSize, viewSize: viewSize)
                                            let box = PixelRect(
                                                x: (drawn.minX - fit.offsetX) / fit.scale, y: (drawn.minY - fit.offsetY) / fit.scale,
                                                width: drawn.width / fit.scale, height: drawn.height / fit.scale)
                                            // 수동 박스는 그 프레임의 위치로만 쓰고, 대상 지정은 그 박스에서 추적을 시작한다.
                                            if model.isDrawingManualBox { model.addManualBox(box) } else { model.select(box: box) }
                                        }
                                        drawn = nil
                                    })
                                // 수동 박스를 그리는 중에 주황색 점선(마지막 추적 상자) 안을 클릭하면 그 자리를 그대로 쓴다.
                                // 점선 상자가 직접 클릭을 받으면 그 안에서 시작한 끌기가 막히므로 여기서 받는다.
                                .simultaneousGesture(SpatialTapGesture().onEnded { value in
                                    if model.isDrawingManualBox, let last = model.lastTrackedBox, rect(last).contains(value.location) {
                                        model.addManualBox(last)
                                    }
                                })
                        }
                        if let drawn {
                            Rectangle().strokeBorder(.orange, lineWidth: 2)
                                .frame(width: drawn.width, height: drawn.height).offset(x: drawn.minX, y: drawn.minY)
                                .allowsHitTesting(false)
                        }
                        if let last = model.lastTrackedBox {
                            // 끊긴 구간에서 참고로 보여 주는 마지막 추적 상자. 수동 박스를 그리는 중에는 클릭해서 그대로 쓸 수 있다.
                            let frame = rect(last)
                            Rectangle().strokeBorder(.orange, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                                .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                                .allowsHitTesting(false)
                        }
                        if model.showsTrackingOverlay, let crop = model.currentCrop {
                            // 결과에 담길 영역. 끌어서 옮기면 그 프레임의 화면을 직접 정한다.
                            let frame = rect(crop)
                            let canMove = model.canMoveCrop
                            // 영상 밖으로는 끌 수 없다.
                            let video = rect(PixelRect(x: 0, y: 0, width: sourceSize.width, height: sourceSize.height))
                            let limited = { (translation: CGSize) -> CGSize in
                                CGSize(
                                    width: min(max(translation.width, video.minX - frame.minX), video.maxX - frame.maxX),
                                    height: min(max(translation.height, video.minY - frame.minY), video.maxY - frame.maxY))
                            }
                            Rectangle().strokeBorder(.white.opacity(cropDrag == nil ? 0.8 : 1), style: StrokeStyle(lineWidth: cropDrag == nil ? 1.5 : 2.5, dash: [6, 4]))
                                .contentShape(Rectangle())
                                .frame(width: frame.width, height: frame.height)
                                .offset(x: frame.minX + (cropDrag?.width ?? 0), y: frame.minY + (cropDrag?.height ?? 0))
                                .gesture(DragGesture(minimumDistance: 4)
                                    .onChanged { cropDrag = limited($0.translation) }
                                    .onEnded { value in
                                        let scale = CoordinateConverter.AspectFit(sourceSize: sourceSize, viewSize: viewSize).scale
                                        let moved = limited(value.translation)
                                        model.moveCrop(dx: moved.width / scale, dy: moved.height / scale)
                                        cropDrag = nil
                                    })
                                .help(canMove ? "끌어서 이 프레임의 화면을 직접 정합니다" : "결과에 담길 영역")
                                // 맨 바깥에 둔다. 도움말이 바깥에 있으면 옮길 수 없는 상태에서도 클릭을 받아, 이 안에서 시작한 박스 그리기가 막힌다.
                                .allowsHitTesting(canMove)
                        }
                        if model.showsTrackingOverlay, model.detections.isEmpty, let box = model.currentBox {
                            let frame = rect(box)
                            // 표시만 한다. 클릭을 받으면 그 안에서 시작한 크롭 끌기가 막힌다.
                            Rectangle().strokeBorder(.green, lineWidth: 2)
                                .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                                .allowsHitTesting(false)
                        }
                        if let manual = model.manualBoxAtCurrentTime, model.canMoveCrop {
                            // 이 프레임의 수동 박스. 클릭하면 고르고, 고른 뒤에는 점 9개로 크기와 위치를 바꾼다.
                            let frame = manualEdit ?? rect(manual.box)
                            Rectangle().strokeBorder(.blue, lineWidth: isEditingManual ? 2.5 : 2)
                                .background(Color.blue.opacity(isEditingManual ? 0.08 : 0.001))
                                .contentShape(Rectangle())
                                .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                                .onTapGesture { model.isEditingManualBox.toggle() }
                                .help(isEditingManual ? "점을 끌어 크기를 바꿉니다. 가운데 점은 위치를 옮깁니다" : "클릭하면 크기를 바꿀 수 있습니다")
                            // 지우기. 박스의 오른쪽 위 바깥에 두어 모서리 점과 겹치지 않게 한다. 화면 밖으로 나가면 안쪽으로 들인다.
                            Button { model.removeManualBox(manual) } label: {
                                Image(systemName: "trash.circle.fill").font(.system(size: 20))
                                    .symbolRenderingMode(.palette).foregroundStyle(.white, .red)
                            }
                            .buttonStyle(.plain)
                            .help("이 수동 박스를 지웁니다")
                            .offset(
                                x: min(frame.maxX + 6, geometry.size.width - 24),
                                y: max(frame.minY - 24, 2))
                            if isEditingManual {
                                let original = rect(manual.box)
                                ForEach(0..<9, id: \.self) { index in
                                    let column = index % 3, row = index / 3
                                    Circle().fill(.white).overlay(Circle().strokeBorder(.blue, lineWidth: 2))
                                        .frame(width: 12, height: 12)
                                        .padding(5).contentShape(Rectangle())
                                        .offset(
                                            x: frame.minX + frame.width * CGFloat(column) / 2 - 11,
                                            y: frame.minY + frame.height * CGFloat(row) / 2 - 11)
                                        .gesture(DragGesture(minimumDistance: 1)
                                            .onChanged { manualEdit = Self.resized(original, column: column, row: row, by: $0.translation) }
                                            .onEnded { value in
                                                let edited = Self.resized(original, column: column, row: row, by: value.translation)
                                                let fit = CoordinateConverter.AspectFit(sourceSize: sourceSize, viewSize: viewSize)
                                                model.updateManualBox(manual, to: PixelRect(
                                                    x: (edited.minX - fit.offsetX) / fit.scale, y: (edited.minY - fit.offsetY) / fit.scale,
                                                    width: edited.width / fit.scale, height: edited.height / fit.scale))
                                                manualEdit = nil
                                            })
                                }
                            }
                        }
                        ForEach(model.detections) { detection in
                            let frame = rect(detection.boundingBox)
                            Rectangle().strokeBorder(.yellow, lineWidth: 2)
                                .background(Color.yellow.opacity(0.08))
                                .contentShape(Rectangle())
                                .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                                .onTapGesture { model.select(detection) }
                                .help("이 사람을 따라갑니다")
                        }
                        // 수동 박스를 그리는 동안에는 위쪽 안내와 겹치므로 감춘다.
                        if model.analysisProgress != nil || model.trajectory != nil, model.isCurrentTimeInFailure, !model.isDrawingManualBox {
                            Text(model.analysisProgress != nil ? "대상을 놓쳤습니다 — 다시 나타나는지 찾는 중" : "추적 끊김 — '인물 찾기'로 같은 사람을 다시 지정하세요")
                                .font(.callout.bold()).padding(6)
                                .background(.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(.white).padding(10)
                        }
                    }
                }
            } else {
                StartView(model: model)
            }
        }
        .background(.black)
        // 다른 프레임으로 가면 고른 것을 푼다.
        .onChange(of: model.manualBoxAtCurrentTime?.timestamp.seconds) { _, _ in model.isEditingManualBox = false; manualEdit = nil }
    }
}

/// 문서를 열고 저장하는 패널. 도구 막대와 메뉴가 함께 쓴다.
@MainActor enum DocumentPanels {
    private static var documentType: UTType { UTType(filenameExtension: FanCamProject.fileExtension) ?? .json }

    static func open(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, documentType] + ["mkv", "webm"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if url.pathExtension.lowercased() == FanCamProject.fileExtension {
                await model.openDocument(url, locate: locateVideo)
            } else {
                await model.open(url)
            }
        }
    }

    /// 이름을 정한 문서가 있으면 그 자리에 저장한다. 문서가 없거나 임시 이름이면 이름과 위치를 묻는다.
    static func save(_ model: AppModel) {
        if let url = model.documentURL, !model.isProvisionalDocument { model.saveDocument(to: url) } else { saveAs(model) }
    }

    /// 이름과 위치를 묻고 저장한다. 임시 이름의 문서는 그 파일의 이름을 바꾼다.
    static func saveAs(_ model: AppModel) {
        guard let suggested = model.suggestedDocumentURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [documentType]
        panel.directoryURL = suggested.deletingLastPathComponent()
        panel.nameFieldStringValue = suggested.lastPathComponent
        if model.isProvisionalDocument { panel.message = "팬캠 문서의 이름을 정합니다. 임시 이름의 파일을 이 이름으로 바꿉니다." }
        if panel.runModal() == .OK, let url = panel.url { model.saveDocumentAs(url) }
    }

    /// 작업 폴더를 고른다. 새 폴더를 만들 수 있다.
    static func chooseWorkFolder(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.message = "작업 폴더를 고르세요. 영상의 복사본(또는 변환한 영상)과 팬캠 문서를 이 폴더에 둡니다."
        panel.prompt = "이 폴더 사용"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let base = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("AutoFanCam", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        panel.directoryURL = model.workFolder ?? base
        if panel.runModal() == .OK, let url = panel.url { model.chooseWorkFolder(url) }
    }

    /// 작업 폴더로 가져올 동영상을 고른다.
    static func chooseVideo(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.message = "작업할 동영상을 고르세요. 작업 폴더로 복사하며, MKV·WebM은 MP4로 변환합니다. 원본은 그대로 둡니다."
        panel.allowedContentTypes = [.movie] + ["mkv", "webm"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.startWork(with: url) }
    }

    /// 문서에 적힌 영상이 없을 때 위치를 묻는다.
    private static func locateVideo(named name: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = "문서의 영상 \(name)을 찾지 못했습니다. 영상 파일을 골라 주세요."
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

enum PreviewWindow {
    static let id = "preview"
}

/// 크롭 결과 미리보기. 본 창의 가운데 칸과 따로 띄우는 창이 함께 쓴다.
struct PreviewView: View {
    let model: AppModel
    /// 참이면 새 창으로 여는 버튼을 보여 준다. 따로 띄운 창 안에서는 끈다.
    var showsOpenWindowButton = true
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(model.analysisProgress != nil ? "추적 중 미리보기" : "결과 미리보기").font(.caption).foregroundStyle(.secondary)
                if showsOpenWindowButton {
                    Button("새 창에서 보기", systemImage: "macwindow.on.rectangle") { openWindow(id: PreviewWindow.id) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help("결과 미리보기를 새 창에서 봅니다")
                }
            }
            .padding(.top, 6)
            if let crop = model.currentCrop, let sourceSize = model.sourceSize, model.isCurrentTimeTracked {
                VideoSurface(player: model.player, crop: (crop, sourceSize))
                    .overlay {
                        // 결과 화면 안에서의 추적 상자. 크롭 영역을 기준으로 위치와 크기를 옮긴다.
                        if model.showsTrackingOverlay, let box = model.currentBox {
                            GeometryReader { geometry in
                                let scale = geometry.size.width / crop.width
                                Rectangle().strokeBorder(.green, lineWidth: 2)
                                    .frame(width: box.width * scale, height: box.height * scale)
                                    .offset(x: (box.x - crop.x) * scale, y: (box.y - crop.y) * scale)
                            }
                            .clipped()
                        }
                    }
                    .aspectRatio(model.reframing.aspectRatio.value, contentMode: .fit)
                    .padding(8)
            } else {
                Spacer()
                Text(model.trajectory == nil && model.analysisProgress == nil
                     ? "대상을 지정하면\n여기에 결과가 보입니다"
                     : "추적되지 않은 구간입니다\n초록색 구간에서만 결과가 보입니다")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

struct InspectorView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section("구도") {
                Picker("템플릿", selection: $model.preset) {
                    ForEach(FramePreset.allCases) { Text($0.title).tag($0) }
                }
                Toggle("인물에 맞춰 자르기", isOn: Binding(
                    get: { model.reframing.personMargin != nil },
                    set: { model.reframing.personMargin = $0 ? 0.1 : nil }))
                if let margin = model.reframing.personMargin {
                    LabeledContent("여백 \(Int((margin * 100).rounded()))%") {
                        Slider(value: Binding(get: { margin }, set: { model.reframing.personMargin = $0 }), in: 0...0.5)
                    }
                    Picker("프레이밍", selection: $model.reframing.framing) {
                        Text("전신").tag(FramingMode.fullBody)
                        Text("상반신").tag(FramingMode.upperBody)
                        Text("클로즈업").tag(FramingMode.closeUp)
                    }
                    .help("추적 상자의 위쪽 일부를 담습니다. 상반신은 위 55%, 클로즈업은 위 30%입니다")
                } else {
                    LabeledContent("확대 \(model.reframing.zoom, format: .number.precision(.fractionLength(2)))") {
                        Slider(value: $model.reframing.zoom, in: 1...3)
                    }
                    LabeledContent("세로 위치 \(model.reframing.verticalAnchor, format: .number.precision(.fractionLength(2)))") {
                        Slider(value: $model.reframing.verticalAnchor, in: 0...1)
                    }
                }
            }
            Section("카메라 움직임") {
                LabeledContent("안정화 \(model.reframing.smoothingTimeConstant, format: .number.precision(.fractionLength(2)))초") {
                    Slider(value: $model.reframing.smoothingTimeConstant, in: 0...2)
                }
                .help("클수록 화면이 부드럽게 움직입니다. 0이면 추적 상자를 그대로 따라갑니다")
                Toggle("Look-ahead", isOn: $model.reframing.usesLookAhead)
                    .help("뒤의 위치까지 보고 안정화해 화면이 대상에 뒤처지지 않게 합니다. 끄면 지난 위치만 봅니다")
                LabeledContent("Dead Zone \(Int((model.reframing.deadZone * 100).rounded()))%") {
                    Slider(value: $model.reframing.deadZone, in: 0...0.3)
                }
                .help("대상이 화면 가운데에서 이 범위 안에서 움직이는 동안에는 화면을 움직이지 않습니다. 화면 크기에 대한 비율입니다")
                Toggle("이동 속도 제한", isOn: Binding(
                    get: { model.reframing.maximumPanSpeed != nil },
                    set: { model.reframing.maximumPanSpeed = $0 ? 1 : nil }))
                if let speed = model.reframing.maximumPanSpeed {
                    LabeledContent("초당 화면 높이의 \(speed, format: .number.precision(.fractionLength(1)))배") {
                        Slider(value: Binding(get: { speed }, set: { model.reframing.maximumPanSpeed = $0 }), in: 0.1...3)
                    }
                    .help("빠르게 움직이는 대상은 화면 가운데에서 벗어날 수 있습니다")
                }
                if model.reframing.personMargin != nil {
                    Toggle("확대 속도 제한", isOn: Binding(
                        get: { model.reframing.maximumZoomSpeed != nil },
                        set: { model.reframing.maximumZoomSpeed = $0 ? 0.5 : nil }))
                    if let speed = model.reframing.maximumZoomSpeed {
                        LabeledContent("\(speed, format: .number.precision(.fractionLength(2)))") {
                            Slider(value: Binding(get: { speed }, set: { model.reframing.maximumZoomSpeed = $0 }), in: 0.05...2)
                        }
                        .help("화면 크기가 1초에 바뀔 수 있는 정도입니다. 0.5면 1초에 약 1.65배까지 바뀝니다")
                    }
                }
            }
            Section("내보내기") {
                Picker("코덱", selection: $model.exportCodec) {
                    Text("H.264").tag(ExportConfiguration.Codec.h264)
                    Text("HEVC").tag(ExportConfiguration.Codec.hevc)
                }
                Picker("해상도", selection: $model.exportResolution) {
                    ForEach(ExportResolution.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("출력 크기", value: "\(Int(model.outputSize.width))x\(Int(model.outputSize.height))")
                Picker("프레임레이트", selection: $model.exportMaximumFrameRate) {
                    Text("원본").tag(Double?.none)
                    Text("최대 60").tag(Double?.some(60))
                    Text("최대 30").tag(Double?.some(30))
                    Text("최대 24").tag(Double?.some(24))
                    // 문서나 명령줄에서 다른 값을 정했으면 그 값도 보여 준다. 없으면 선택 상자가 비어 보인다.
                    if let rate = model.exportMaximumFrameRate, ![60, 30, 24].contains(rate) {
                        Text("최대 \(rate, format: .number.precision(.fractionLength(0...2)))").tag(Double?.some(rate))
                    }
                }
                .help("원본이 더 빠를 때만 프레임을 건너뜁니다. 프레임을 새로 만들지는 않습니다")
                Picker("화질", selection: $model.exportQuality) {
                    Text("높음").tag(ExportConfiguration.Quality?.some(.high))
                    Text("보통").tag(ExportConfiguration.Quality?.some(.medium))
                    Text("낮음").tag(ExportConfiguration.Quality?.some(.low))
                    Text("자동").tag(ExportConfiguration.Quality?.none)
                }
                Toggle("추적된 구간만 내보내기", isOn: $model.exportsTrackedOnly)
                    .help("추적이 끊긴 구간을 잘라 내고 추적된 구간만 이어 붙입니다")
                LabeledContent("길이", value: timeText(model.exportDuration))
            }
            Section("추적") {
                Picker("추적 간격", selection: $model.trackingInterval) {
                    Text("모든 프레임").tag(0.0)
                    Text("0.1초마다").tag(0.1)
                    Text("0.2초마다").tag(0.2)
                    Text("0.5초마다").tag(0.5)
                }
                .help("간격이 길수록 빨리 끝나지만 빠른 움직임을 놓칠 수 있습니다. 다음 추적부터 적용됩니다")
                Toggle("추적 상자 표시", isOn: $model.showsTrackingOverlay)
                Toggle("추적된 구간만 재생", isOn: $model.playsTrackedOnly)
                LabeledContent("지정한 곳", value: "\(model.seeds.count)")
                LabeledContent("끊긴 구간", value: "\(model.failures.count)")
                if let selected = model.selectedSpan {
                    LabeledContent("고른 구간", value: "\(timeText(selected.lowerBound)) ~ \(timeText(selected.upperBound))")
                    Button("구간 선택 풀기") { model.clearSelectedSpan() }
                }
                LabeledContent("수동 박스", value: "\(model.manualBoxes.count)")
                Button("이 위치의 수동 박스 지우기") { model.removeNearestManualBox() }
                    .disabled(!model.hasManualBoxNearby || model.isBusy)
                Button("지정 모두 지우기", role: .destructive) { model.reset() }
                    .disabled(model.seeds.isEmpty || model.isBusy)
            }
            if let metadata = model.metadata {
                Section("영상") {
                    LabeledContent("해상도", value: "\(Int(metadata.displaySize.width))x\(Int(metadata.displaySize.height))")
                    LabeledContent("길이", value: timeText(metadata.duration.seconds))
                    LabeledContent("프레임레이트", value: String(format: "%.2f", metadata.nominalFrameRate))
                    LabeledContent("코덱", value: metadata.videoCodec)
                    LabeledContent("오디오", value: metadata.audioCodecs.isEmpty ? "없음" : metadata.audioCodecs.joined(separator: ", "))
                }
            }
        }
    }
}

/// 영상이 없을 때의 시작 화면. 새 영상으로 작업을 시작하는 순서를 안내한다.
struct StartView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Label("새 팬캠 시작하기", systemImage: "film.stack").font(.title2.bold())
                Text("여러 인물 중 한 명을 골라 그 사람이 포커스된 영상을 만듭니다. 아래 순서로 시작하세요.")
                    .foregroundStyle(.secondary)
            }
            step(1, "작업 폴더 지정", done: model.workFolder != nil,
                 detail: model.workFolder?.path ?? "영상의 복사본(또는 변환한 영상)과 팬캠 문서(.fancam)를 이 폴더에 둡니다.") {
                Button(model.workFolder == nil ? "작업 폴더 지정…" : "다른 폴더…") { DocumentPanels.chooseWorkFolder(model) }
                    .uiTestFrame("start-folder")
            }
            step(2, "동영상 불러오기", done: false,
                 detail: "작업 폴더로 복사합니다. MKV·WebM은 MP4로 변환해 넣습니다. 원본은 건드리지 않습니다.") {
                Button("동영상 불러오기…") { DocumentPanels.chooseVideo(model) }
                    .disabled(model.workFolder == nil)
                    .help(model.workFolder == nil ? "먼저 작업 폴더를 지정하세요" : "작업할 동영상을 고릅니다")
                    .uiTestFrame("start-video")
            }
            step(3, "작업 진행", done: false,
                 detail: "영상이 열리면 새 팬캠 문서가 작업 폴더에 임시 이름으로 만들어집니다. 원하는 장면에서 멈추고 '인물 찾기'로 따라갈 사람을 고르세요. 저장(⌘S)할 때 문서의 이름을 정합니다.") {
                EmptyView()
            }
            if model.isCopyingVideo || model.importProgress != nil {
                HStack(spacing: 8) {
                    if let progress = model.importProgress {
                        ProgressView(value: progress).frame(width: 220)
                        Text("변환 \(Int(progress * 100))%").monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                        Text("작업 폴더로 복사하는 중")
                    }
                }
                .foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 8) {
                Text("이미 만든 문서가 있으면").foregroundStyle(.secondary)
                Button("문서나 영상 열기…") { DocumentPanels.open(model) }
                Text("창에 파일을 끌어다 놓아도 됩니다.").foregroundStyle(.secondary)
            }
        }
        .padding(28)
        .frame(maxWidth: 560, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .disabled(model.isBusy)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private func step<Action: View>(_ number: Int, _ title: String, done: Bool, detail: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle.fill")
                .font(.title2).foregroundStyle(done ? .green : .accentColor)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                action()
            }
        }
    }
}

/// 타임라인에서 고른 구간의 시작, 끝, 길이를 보여 주고 그 구간을 지우게 한다.
/// 고른 구간이 없으면 타임라인 색의 뜻을 보여 준다.
private struct SpanInfoBar: View {
    let model: AppModel
    /// 지우기를 한 번 누르면 참이 되고, 한 번 더 눌러야 지운다.
    @State private var isConfirmingDelete = false

    var body: some View {
        HStack(spacing: 10) {
            if let span = model.selectedSpan, let kind = model.selectedSpanKind {
                Circle().fill(color(kind)).frame(width: 9, height: 9)
                Text(title(kind)).fontWeight(.semibold)
                Button { model.jump(to: span.lowerBound) } label: {
                    Label("시작 \(timeText(span.lowerBound))", systemImage: "arrow.left.to.line").monospacedDigit()
                }
                .help("구간의 첫 프레임으로 이동")
                .uiTestFrame("span-start")
                Button { model.jump(to: span.upperBound) } label: {
                    Label("끝 \(timeText(span.upperBound))", systemImage: "arrow.right.to.line").monospacedDigit()
                }
                .help("구간의 마지막 프레임으로 이동")
                .uiTestFrame("span-end")
                Text(String(format: "길이 %.2f초", span.upperBound - span.lowerBound)).monospacedDigit().foregroundStyle(.secondary)
                if kind != .failure, kind != .blank {
                    Text(detail(kind, span)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if kind != .failure {
                    if isConfirmingDelete {
                        Text(confirmText(kind, span))
                            .foregroundStyle(.red).lineLimit(1)
                        Button("지우기", role: .destructive) {
                            isConfirmingDelete = false
                            model.deleteSelectedSpan()
                        }
                        .uiTestFrame("span-delete-confirm")
                        Button("취소") { isConfirmingDelete = false }
                            .uiTestFrame("span-delete-cancel")
                    } else {
                        Button { isConfirmingDelete = true } label: {
                            Label(kind == .blank ? "공백 지우기" : kind == .tracked ? "추적 구간 지우기" : (span.upperBound - span.lowerBound < 0.001 ? "수동 박스 지우기" : "이 수동 구간 지우기"), systemImage: "trash")
                        }
                        .uiTestFrame("span-delete")
                    }
                }
                blankButtons
                Button("선택 풀기", systemImage: "xmark.circle") { model.clearSelectedSpan() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            } else {
                legend(.green.opacity(0.75), "자동 추적")
                legend(.blue.opacity(0.8), "수동 박스 구간(위 줄)")
                HStack(spacing: 4) {
                    Image(systemName: "line.diagonal").font(.system(size: 10, weight: .bold)).foregroundStyle(.blue)
                        .frame(width: 12, height: 9).background(.green.opacity(0.25))
                    Text("추적 결과 대신 수동 박스를 쓰는 곳")
                }
                legend(.red, "추적 끊김")
                legend(.yellow, "대상 지정")
                legend(.gray.opacity(0.6), "공백")
                Spacer()
                Text("구간을 누르면 시작과 끝을 확인하고 지울 수 있습니다").foregroundStyle(.tertiary).lineLimit(1)
                blankButtons
            }
        }
        .font(.caption)
        .controlSize(.small)
        .frame(height: 22)
        .padding(.horizontal, 12).padding(.bottom, 6)
        .disabled(model.analysisProgress != nil)
        .onChange(of: model.selectedSpan) { _, _ in isConfirmingDelete = false }
    }

    /// 지금 위치에 공백의 시작과 끝을 넣는 버튼.
    @ViewBuilder private var blankButtons: some View {
        if let pending = model.pendingBlankStart {
            Text("공백 시작 \(timeText(pending))").monospacedDigit().foregroundStyle(.purple)
            Button("거두기") { model.cancelPendingBlank() }
                .help("넣어 둔 공백 시작을 거둡니다")
                .uiTestFrame("blank-cancel")
        }
        Button { model.markBlankStart() } label: { Label("공백 시작", systemImage: "chevron.left.to.line") }
            .help("이 프레임부터 공백으로 합니다. 이어서 공백 끝을 넣습니다 ([)")
            .disabled(model.videoURL == nil || model.isBusy)
            .uiTestFrame("blank-start")
        Button { model.markBlankEnd() } label: { Label("공백 끝", systemImage: "chevron.right.to.line") }
            .help("공백 시작부터 이 프레임까지를 공백으로 합니다. 공백 시작이 없으면 추적 구간의 처음부터입니다 (])")
            .disabled(model.videoURL == nil || model.isBusy)
            .uiTestFrame("blank-end")
    }

    private func confirmText(_ kind: AppModel.SpanKind, _ span: ClosedRange<Double>) -> String {
        if kind == .blank { return "공백을 지웁니다. 이 구간의 추적 결과가 다시 쓰입니다." }
        if kind == .tracked { return "이 구간의 추적 결과를 지웁니다. 되돌릴 수 없습니다." }
        return span.upperBound - span.lowerBound < 0.001
            ? "이 수동 박스를 지웁니다."
            : "앞뒤 수동 박스 사이만 끊긴 구간으로 바꿉니다. 양 끝의 수동 박스는 남습니다."
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 12, height: 9)
            Text(text)
        }
        .foregroundStyle(.secondary)
    }

    private func color(_ kind: AppModel.SpanKind) -> Color {
        switch kind {
        case .tracked: .green
        case .manual: .blue
        case .failure: .red
        case .blank: .gray
        }
    }

    private func title(_ kind: AppModel.SpanKind) -> String {
        switch kind {
        case .tracked: "추적 구간"
        case .manual: "수동 구간"
        case .failure: "끊긴 구간"
        case .blank: "공백"
        }
    }

    private func detail(_ kind: AppModel.SpanKind, _ span: ClosedRange<Double>) -> String {
        let boxes = model.manualBoxes(in: span).count
        switch kind {
        case .tracked:
            let overridden = model.overriddenSpans
                .filter { $0.upperBound > span.lowerBound && $0.lowerBound < span.upperBound }
                .reduce(0.0) { $0 + min($1.upperBound, span.upperBound) - max($1.lowerBound, span.lowerBound) }
            return boxes == 0 ? "수동 박스 없음" : String(format: "수동 박스 %d개가 %.2f초를 대신함", boxes, overridden)
        case .manual:
            return span.upperBound - span.lowerBound < 0.001 ? "이어지지 않은 수동 박스" : "앞뒤 수동 박스 사이"
        case .failure, .blank:
            return ""
        }
    }
}

/// 재생 버튼과 타임라인.
private struct TransportView: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Button("이전 끊긴 구간", systemImage: "backward.end.alt") { model.jumpToFailure(forward: false) }
            Button("한 프레임 뒤로", systemImage: "backward.frame") { model.step(frames: -1) }.help("한 프레임 뒤로 (⇧←)")
            Button(model.isPlaying ? "일시정지" : "재생", systemImage: model.isPlaying ? "pause.fill" : "play.fill") { model.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
                .uiTestFrame("play")
            Button("한 프레임 앞으로", systemImage: "forward.frame") { model.step(frames: 1) }.help("한 프레임 앞으로 (⇧→)")
            Button("다음 끊긴 구간", systemImage: "forward.end.alt") { model.jumpToFailure(forward: true) }
            Text("\(timeText(model.currentTime)) / \(timeText(model.duration))").monospacedDigit().frame(width: 130)
            TimelineBar(model: model)
        }
        .labelStyle(.iconOnly)
        .disabled(model.videoURL == nil || model.analysisProgress != nil)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// 위 줄에 수동 박스가 정하는 구간(파랑)과 수동 박스(마름모), 아래 줄에 자동 추적 구간(초록), 끊긴 구간(빨강), 지정한 곳(노랑)을 그린다.
/// 두 줄이 겹치는 곳은 수동 박스가 쓰이므로 아래 줄을 파란 빗금으로 그린다.
/// 끌어서 이동한다. 구간을 클릭하면 그 구간을 고르고, 빨간 구간이면 첫 프레임으로 간다.
/// 확대하면 재생 위치 주변만 보여 주고, 프레임 눈금이 나타난다. 아래의 얇은 띠는 전체 길이에서 보이는 범위다.
private struct TimelineBar: View {
    let model: AppModel
    /// 1이면 전체 길이가 보인다. 값은 모델에 둔다.
    private var zoom: Double {
        get { model.timelineZoom }
        nonmutating set { model.timelineZoom = newValue }
    }
    /// 보이는 범위의 시작 시각(초).
    private var windowStart: Double {
        get { model.timelineWindowStart }
        nonmutating set { model.timelineWindowStart = newValue }
    }
    @State private var pinchBase: Double?
    @State private var panBase: Double?

    private var duration: Double { max(model.duration, 0.001) }
    /// 가장 크게 확대하면 1초가 보인다.
    private var maximumZoom: Double { max(1, duration) }
    private var visible: Double { duration / zoom }
    private var start: Double { min(max(0, windowStart), duration - visible) }

    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let start = start
                let visible = visible
                let x = { (seconds: Double) -> CGFloat in CGFloat((seconds - start) / visible) * width }
                let time = { (position: CGFloat) -> Double in start + Double(position / width) * visible }
                let isVisible = { (seconds: Double) -> Bool in seconds >= start && seconds <= start + visible }
                VStack(spacing: 2) {
                    // 사용자가 직접 지정한 곳. 누르면 그 프레임으로 간다.
                    ZStack(alignment: .leading) {
                        Color.clear
                        ForEach(model.seeds.filter { isVisible($0.timestamp.seconds) }) { seed in
                            Button { model.jump(to: seed.timestamp.seconds) } label: {
                                Image(systemName: "mappin.circle.fill").font(.system(size: 13)).foregroundStyle(.yellow)
                            }
                            .buttonStyle(.plain)
                            .help("대상 지정 \(timeText(seed.timestamp.seconds))")
                            .offset(x: x(seed.timestamp.seconds) - 7)
                        }
                        ForEach(model.manualBoxes.filter { isVisible($0.timestamp.seconds) }) { box in
                            Button { model.jump(to: box.timestamp.seconds) } label: {
                                Image(systemName: "square.dashed.inset.filled").font(.system(size: 12)).foregroundStyle(.blue)
                            }
                            .buttonStyle(.plain)
                            .help("수동 박스 \(timeText(box.timestamp.seconds))")
                            .offset(x: x(box.timestamp.seconds) - 7)
                        }
                    }
                    .frame(height: 16)
                    // 위 줄은 수동 박스가 정하는 구간, 아래 줄은 자동 추적 구간이다.
                    // 두 줄이 겹치는 곳은 수동 박스가 쓰이므로 아래 줄을 빗금으로 흐리게 그린다.
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                        // 수동 줄.
                        ForEach(Array(model.manualSpans.enumerated()), id: \.offset) { _, span in
                            bar(from: span.lowerBound, to: span.upperBound, start: start, visible: visible, width: width, color: .blue.opacity(0.8))
                                .frame(height: Self.manualLane)
                        }
                        ForEach(model.manualBoxes.filter { isVisible($0.timestamp.seconds) }) { box in
                            Rectangle().fill(.white).frame(width: 6, height: 6).rotationEffect(.degrees(45))
                                .overlay(Rectangle().stroke(.blue, lineWidth: 1.5).rotationEffect(.degrees(45)))
                                .offset(x: x(box.timestamp.seconds) - 3, y: (Self.manualLane - 6) / 2)
                        }
                        // 자동 추적 줄.
                        Group {
                            ForEach(Array(model.autoSpans.enumerated()), id: \.offset) { _, span in
                                bar(from: span.lowerBound, to: span.upperBound, start: start, visible: visible, width: width, color: .green.opacity(0.75))
                            }
                            ForEach(Array(model.overriddenSpans.enumerated()), id: \.offset) { _, span in
                                overridden(from: span.lowerBound, to: span.upperBound, start: start, visible: visible, width: width)
                            }
                            ForEach(Array(model.failures.enumerated()), id: \.offset) { _, failure in
                                bar(from: failure.span.start.seconds, to: failure.span.end.seconds, start: start, visible: visible, width: width, color: .red)
                            }
                            ForEach(model.seeds.filter { isVisible($0.timestamp.seconds) }) { seed in
                                Rectangle().fill(.yellow).frame(width: 3).offset(x: x(seed.timestamp.seconds) - 1.5)
                            }
                        }
                        .frame(height: 30 - Self.manualLane - 1, alignment: .leading)
                        .offset(y: Self.manualLane + 1)
                        // 공백. 두 줄을 모두 덮는 회색 빗금으로 그린다.
                        ForEach(Array(model.blankSpans.enumerated()), id: \.offset) { _, span in
                            blank(from: span.lowerBound, to: span.upperBound, start: start, visible: visible, width: width)
                        }
                        // 넣어 둔 '공백 시작'.
                        if let pending = model.pendingBlankStart, isVisible(pending) {
                            Path { path in
                                path.move(to: CGPoint(x: 7, y: 1))
                                path.addLine(to: CGPoint(x: 1, y: 1))
                                path.addLine(to: CGPoint(x: 1, y: 29))
                                path.addLine(to: CGPoint(x: 7, y: 29))
                            }
                            .stroke(.purple, style: StrokeStyle(lineWidth: 3, lineCap: .square))
                            .frame(width: 8, height: 30)
                            .offset(x: x(pending) - 1)
                            .allowsHitTesting(false)
                        }
                        frameTicks(start: start, visible: visible, width: width)
                        if let selected = model.selectedSpan, selected.upperBound >= start, selected.lowerBound <= start + visible {
                            // 고른 구간. 종류에 따라 그 줄에만 테두리를 두르고, 시작과 끝에 손잡이를 세운다.
                            let low = max(selected.lowerBound, start), high = min(selected.upperBound, start + visible)
                            let isManual = model.selectedSpanKind == .manual, isBlank = model.selectedSpanKind == .blank
                            let top: CGFloat = isManual || isBlank ? 0 : Self.manualLane + 1
                            let height: CGFloat = isBlank ? 30 : (isManual ? Self.manualLane : 30 - Self.manualLane - 1)
                            Rectangle().strokeBorder(.white, lineWidth: 2)
                                .frame(width: max(4, x(high) - x(low)), height: height).offset(x: x(low), y: top)
                            if selected.lowerBound >= start {
                                edgeHandle(pointsRight: true).offset(x: x(selected.lowerBound) - 1)
                            }
                            if selected.upperBound <= start + visible {
                                edgeHandle(pointsRight: false).offset(x: x(selected.upperBound) - 5)
                            }
                        }
                        if isVisible(model.currentTime) {
                            Rectangle().fill(.primary).frame(width: 2, height: 30).offset(x: x(model.currentTime) - 1)
                        }
                    }
                    .frame(height: 30)
                    .clipped()
                    .contentShape(Rectangle())
                    .uiTestFrame("timeline")
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            model.seek(to: time(min(max(0, value.location.x), width)))
                        }
                        .onEnded { value in
                            // 끌지 않고 클릭만 했으면 그 자리의 구간을 고른다. 끊긴 구간(빨강)이면 첫 프레임으로 간다.
                            if abs(value.translation.width) < 3 {
                                // 위 줄(수동)을 눌렀으면 수동 구간을, 아래 줄이면 추적 구간을 고른다.
                                model.selectSegment(at: time(value.location.x), prefersManual: value.location.y <= Self.manualLane + 1)
                            }
                        })
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { value in
                            let base = pinchBase ?? zoom
                            pinchBase = base
                            setZoom(base * value.magnification)
                        }
                        .onEnded { _ in pinchBase = nil })
                    // 전체 길이에서 지금 보이는 범위. 끌어서 옮긴다.
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(zoom > 1 ? Color.accentColor : Color.secondary.opacity(0.4))
                            .frame(width: max(8, width / zoom))
                            .offset(x: min(CGFloat(start / duration) * width, width - max(8, width / zoom)))
                    }
                    .frame(height: 6)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard zoom > 1 else { return }
                            let base = panBase ?? (abs(value.startLocation.x / width * duration - (start + visible / 2)) <= visible / 2
                                ? start : Double(value.startLocation.x / width) * duration - visible / 2)
                            panBase = base
                            windowStart = min(max(0, base + Double(value.translation.width / width) * duration), duration - visible)
                        }
                        .onEnded { _ in panBase = nil })
                }
            }
            .frame(height: 58)
            HStack(spacing: 2) {
                Button("타임라인 축소", systemImage: "minus.magnifyingglass") { setZoom(zoom / 2) }
                    .disabled(zoom <= 1)
                Button { setZoom(1) } label: { Text(zoomText).monospacedDigit().frame(width: 44) }
                    .help("전체 보기").disabled(zoom <= 1)
                Button("타임라인 확대", systemImage: "plus.magnifyingglass") { setZoom(zoom * 2) }
                    .disabled(zoom >= maximumZoom)
            }
            .buttonStyle(.borderless)
        }
        .onChange(of: model.currentTime) { _, now in follow(now) }
        .onChange(of: model.duration) { _, _ in zoom = 1; windowStart = 0 }
        // 배율이 바뀐 뒤 재생 위치가 보이는 범위 밖이면 가운데로 가져온다.
        .onChange(of: model.timelineZoom) { _, _ in
            let now = model.currentTime
            if zoom > 1, now < start || now > start + visible {
                windowStart = min(max(0, now - visible / 2), duration - visible)
            }
        }
    }

    /// 수동 줄의 높이. 나머지는 자동 추적 줄이다.
    private static let manualLane: CGFloat = 9

    /// 고른 구간의 시작이나 끝에 세우는 손잡이. 안쪽으로 꺾인 대괄호 모양이다.
    private func edgeHandle(pointsRight: Bool) -> some View {
        Path { path in
            let outer: CGFloat = pointsRight ? 1 : 5, inner: CGFloat = pointsRight ? 6 : 0
            path.move(to: CGPoint(x: inner, y: 1))
            path.addLine(to: CGPoint(x: outer, y: 1))
            path.addLine(to: CGPoint(x: outer, y: 29))
            path.addLine(to: CGPoint(x: inner, y: 29))
        }
        .stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .square))
        .shadow(color: .black.opacity(0.7), radius: 1)
        .frame(width: 6, height: 30)
        .allowsHitTesting(false)
    }

    /// 공백. 배경색으로 덮고 회색 빗금을 긋는다.
    private func blank(from low: Double, to high: Double, start: Double, visible: Double, width: CGFloat) -> some View {
        let a = max(low, start), b = min(high, start + visible)
        let left = CGFloat((a - start) / visible) * width
        let length = b >= a ? max(2, CGFloat((b - a) / visible) * width) : 0
        return Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .windowBackgroundColor)))
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.gray.opacity(0.3)))
            var offset: CGFloat = -size.height
            while offset < size.width {
                var line = Path()
                line.move(to: CGPoint(x: offset, y: 0))
                line.addLine(to: CGPoint(x: offset + size.height, y: size.height))
                context.stroke(line, with: .color(.gray.opacity(0.9)), lineWidth: 1.5)
                offset += 7
            }
        }
        .frame(width: length, height: 30).offset(x: left).opacity(b >= a ? 1 : 0)
        .allowsHitTesting(false)
    }

    /// 자동 추적 결과가 있지만 수동 박스가 대신 쓰이는 곳. 초록을 가리고 파란 빗금을 긋는다.
    private func overridden(from low: Double, to high: Double, start: Double, visible: Double, width: CGFloat) -> some View {
        let a = max(low, start), b = min(high, start + visible)
        let left = CGFloat((a - start) / visible) * width
        let length = b >= a ? max(2, CGFloat((b - a) / visible) * width) : 0
        return Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .windowBackgroundColor)))
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.green.opacity(0.25)))
            var offset: CGFloat = -size.height
            while offset < size.width {
                var line = Path()
                line.move(to: CGPoint(x: offset, y: size.height))
                line.addLine(to: CGPoint(x: offset + size.height, y: 0))
                context.stroke(line, with: .color(.blue.opacity(0.85)), lineWidth: 1.5)
                offset += 5
            }
        }
        .frame(width: length).offset(x: left).opacity(b >= a ? 1 : 0)
        .allowsHitTesting(false)
    }

    private var zoomText: String { zoom < 10 ? String(format: "×%.1f", zoom) : String(format: "×%.0f", zoom) }

    private func bar(from low: Double, to high: Double, start: Double, visible: Double, width: CGFloat, color: Color) -> some View {
        // 보이는 범위로 잘라 그린다. 범위 밖이면 그리지 않는다.
        let a = max(low, start), b = min(high, start + visible)
        let left = CGFloat((a - start) / visible) * width
        let length = CGFloat((b - a) / visible) * width
        return Rectangle().fill(color).frame(width: b >= a ? max(1, length) : 0).offset(x: left).opacity(b >= a ? 1 : 0)
    }

    /// 프레임 하나가 6포인트보다 넓게 보이면 프레임 경계에 눈금을 긋는다.
    @ViewBuilder private func frameTicks(start: Double, visible: Double, width: CGFloat) -> some View {
        if let rate = model.metadata?.nominalFrameRate, rate > 0, width / CGFloat(visible * rate) >= 6 {
            Canvas { context, size in
                var index = (start * rate).rounded(.up)
                while index / rate <= start + visible {
                    let position = CGFloat((index / rate - start) / visible) * size.width
                    context.fill(Path(CGRect(x: position, y: size.height - 8, width: 1, height: 8)), with: .color(.primary.opacity(0.45)))
                    index += 1
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// 재생 위치를 그 자리에 둔 채 확대하거나 축소한다.
    private func setZoom(_ value: Double) {
        let oldStart = start, oldVisible = visible
        let now = model.currentTime
        // 재생 위치가 보이지 않으면 가운데로 가져온다.
        let ratio = now >= oldStart && now <= oldStart + oldVisible ? (now - oldStart) / oldVisible : 0.5
        zoom = min(max(1, value), maximumZoom)
        windowStart = min(max(0, now - ratio * visible), duration - visible)
    }

    /// 재생 위치가 보이는 범위를 벗어나면 따라간다.
    private func follow(_ now: Double) {
        guard zoom > 1, panBase == nil else { return }
        if now > start + visible {
            windowStart = min(now - visible * 0.05, duration - visible)
        } else if now < start {
            windowStart = max(0, now - visible * 0.5)
        }
    }
}

private struct StatusBar: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            if let progress = model.analysisProgress {
                ProgressView(value: progress).frame(width: 160)
                Text("\(model.analysisPhase) \(Int(progress * 100))%").monospacedDigit()
                Button("여기서 멈춤") { model.stopAnalysis() }
                    .help("지금까지 추적한 결과는 남기고 멈춥니다. 잘못 따라가기 시작했을 때 누르고 다시 지정하세요")
            } else if model.isCopyingVideo {
                ProgressView().controlSize(.small)
                Text("복사하는 중")
            } else if let progress = model.importProgress {
                ProgressView(value: progress).frame(width: 160)
                Text("가져오기 \(Int(progress * 100))%").monospacedDigit()
                Button("취소") { model.cancelImport() }
            } else if let progress = model.exportProgress {
                ProgressView(value: progress).frame(width: 160)
                Text("내보내기 \(Int(progress * 100))%").monospacedDigit()
                Button("취소") { model.cancelExport() }
            }
            Text(model.status).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(model.detectorName).font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

private func timeText(_ seconds: Double) -> String {
    let total = max(0, seconds)
    return String(format: "%d:%05.2f", Int(total) / 60, total.truncatingRemainder(dividingBy: 60))
}
