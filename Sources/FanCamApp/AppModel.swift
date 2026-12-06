import AVFoundation
import FanCamCore
import Foundation
import Observation

/// 앱의 상태와 동작. 화면은 이 모델만 본다.
@MainActor
@Observable
final class AppModel {
    // 영상
    private(set) var videoURL: URL?
    private(set) var metadata: VideoMetadata?
    let player = AVPlayer()
    private(set) var currentTime = 0.0
    private(set) var isPlaying = false

    // 대상 선택
    /// 멈춘 프레임에서 검출한 인물. 재생하거나 이동하면 비운다.
    private(set) var detections: [PersonDetection] = []
    private var detectionTimestamp: VideoTimestamp?
    private(set) var isDetecting = false
    /// 참이면 화면에서 사람을 고르는 중이다. 박스를 클릭하거나 직접 그려 지정한다.
    private(set) var isPickingTarget = false

    // 추적
    private(set) var seeds: [TrackingSeed] = []
    /// 화면과 크롭에 쓰는 경로. 자동 추적 결과에 수동 박스를 채워 넣은 것이다.
    private(set) var trajectory: TrackingTrajectory?
    /// 자동 추적만의 결과. 다시 추적하면 이것을 고친다.
    private var autoTrajectory: TrackingTrajectory?
    /// 대상이 가려진 구간에 직접 그린 박스.
    private(set) var manualBoxes: [TrackingSeed] = []
    /// 사용자가 지운 수동 구간. 그 안으로는 수동 박스를 잇지 않아 끊긴 구간(빨강)으로 보인다.
    private(set) var manualGaps: [TimeSpan] = []
    /// 사용자가 일부러 비워 둔 구간(공백). 그 안의 추적 결과와 수동 박스는 쓰지 않는다. 공백을 지우면 다시 쓰인다.
    private(set) var blanks: [TimeSpan] = []
    /// '공백 시작'을 넣은 시각(초). '공백 끝'을 넣으면 그 사이가 공백이 된다.
    private(set) var pendingBlankStart: Double?
    /// 화면에 그리는 공백(초).
    var blankSpans: [ClosedRange<Double>] { blanks.map { $0.start.seconds...$0.end.seconds } }
    /// 참이면 현재 프레임의 수동 박스를 골라 크기와 위치를 바꾸는 중이다.
    var isEditingManualBox = false
    /// 참이면 현재 프레임에 수동 박스를 그리는 중이다.
    private(set) var isDrawingManualBox = false
    private var observationTimes: [Double] = []
    /// nil이 아니면 분석 중이다. 0에서 1 사이.
    private(set) var analysisProgress: Double?
    /// 추적이 진행되는 동안 화면에 보이는 프레임의 추적 결과. 놓친 프레임이면 박스가 nil이다.
    private(set) var liveBox: PixelRect?
    private(set) var liveLost = false
    /// 추적이 가장 최근에 처리한 프레임. 화면은 이 프레임을 따라간다.
    private var pendingLive: (time: VideoTimestamp, box: PixelRect?)?
    private var isFollowingLive = false
    private var analysisTask: Task<Void, Never>?
    private(set) var analysisPhase = ""
    private var stopFlag: StopFlag?
    /// 추적할 프레임 사이의 간격(초). 0이면 모든 프레임을 추적한다. 다음 추적부터 적용된다.
    var trackingInterval = 0.1
    /// 원본 화면과 결과 미리보기에 추적 상자를 겹쳐 그릴지.
    var showsTrackingOverlay = true
    /// 관측이 이어지는 구간(초). 추적이 실제로 진행된 곳이다.
    private(set) var trackedSpans: [ClosedRange<Double>] = []
    /// 자동 추적 결과가 있는 구간(초). 수동 박스가 대신한 곳도 들어 있다.
    private(set) var autoSpans: [ClosedRange<Double>] = []
    /// 수동 박스가 정하는 구간(초). 수동 박스에서 앞뒤로 이어 채운 곳이다.
    private(set) var manualSpans: [ClosedRange<Double>] = []
    /// 자동 추적 결과가 있지만 수동 박스가 대신 쓰이는 구간(초).
    private(set) var overriddenSpans: [ClosedRange<Double>] = []
    /// 타임라인에서 고른 구간(초). 이 구간 안에서 대상을 지정하면 이 구간만 다시 추적한다.
    private(set) var selectedSpan: ClosedRange<Double>? { didSet { if selectedSpan == nil { selectedSpanKind = nil } } }
    /// 고른 구간의 종류.
    private(set) var selectedSpanKind: SpanKind?

    enum SpanKind: Equatable {
        /// 자동 추적 구간.
        case tracked
        /// 수동 박스만으로 채운 구간.
        case manual
        /// 추적이 끊긴 구간.
        case failure
        /// 사용자가 일부러 비워 둔 구간.
        case blank
    }
    /// 타임라인의 확대 배율. 1이면 전체 길이가 보인다.
    var timelineZoom = 1.0
    /// 확대한 타임라인에서 보이는 범위의 시작 시각(초).
    var timelineWindowStart = 0.0
    /// 타임라인 배율을 `factor`배로 바꾼다. 가장 크게 확대하면 1초가 보인다.
    func zoomTimeline(by factor: Double) {
        timelineZoom = min(max(1, timelineZoom * factor), max(1, duration))
    }

    /// 참이면 재생할 때 추적된 구간만 이어서 보여 준다.
    var playsTrackedOnly = true

    // 리프레이밍
    /// 기본은 인물에 맞추는 구도다. 인물을 가운데 두고 여백을 조금만 둔다.
    var reframing = ReframingConfiguration(personMargin: 0.1) { didSet { if reframing != oldValue { rebuildCropPath() } } }
    private(set) var cropPath: CropPath?

    // 내보내기
    var exportCodec: ExportConfiguration.Codec = .h264
    var exportResolution: ExportResolution = .p1080
    /// 출력 프레임레이트의 상한. nil이면 원본 그대로다.
    var exportMaximumFrameRate: Double?
    /// nil이면 인코더가 비트레이트를 정한다.
    var exportQuality: ExportConfiguration.Quality? = .high
    /// 참이면 추적된 구간만 잘라 이어 붙여 내보낸다.
    var exportsTrackedOnly = false
    private(set) var exportProgress: Double?
    /// nil이 아니면 MKV 같은 영상을 변환해 가져오는 중이다. 0에서 1 사이.
    private(set) var importProgress: Double?
    private var importTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?

    private(set) var status = "영상을 열어 주세요. 창에 파일을 끌어다 놓아도 됩니다."
    private(set) var detectorName = ""

    /// 바깥 세계로 나가는 포트들. 파일, 영상 변환, 추적, 내보내기는 모두 이것을 거친다.
    private let ports: AppDependencies
    /// 검출기가 준비됐는지. 영상을 처음 열 때 준비한다.
    private var isTrackerReady = false
    /// 지금 설정의 분석 엔진 버전.
    private var engine: EngineVersion? { ports.tracking.engine(sampleInterval: trackingInterval) }
    /// 추적 간격과 상관없는 기준 엔진 버전. 캐시와 문서에 적는다.
    private var baseEngine: EngineVersion? { ports.tracking.engine(sampleInterval: 0) }
    private var fingerprint: AssetFingerprint?
    /// 지금 편집하는 문서. nil이면 아직 문서로 저장하지 않았다(분석 캐시에만 있다).
    private(set) var documentURL: URL?
    /// 참이면 지금 문서는 시작한 날짜로 지은 임시 이름을 쓰고 있다. 저장할 때 이름을 정한다.
    private(set) var isProvisionalDocument = false
    /// 작업 폴더. 영상의 복사본(또는 변환한 영상)과 팬캠 문서를 여기에 둔다.
    private(set) var workFolder: URL?
    /// 참이면 영상을 작업 폴더로 복사하는 중이다.
    private(set) var isCopyingVideo = false
    private var timeObserver: Any?

    var duration: Double { metadata?.duration.seconds ?? 0 }
    var sourceSize: PixelSize? { metadata?.displaySize }
    var isBusy: Bool { analysisProgress != nil || exportProgress != nil || importProgress != nil || isCopyingVideo }
    var failures: [TrackingFailure] { trajectory?.failures ?? [] }

    init(dependencies: AppDependencies) {
        ports = dependencies
        // 재생 위치를 화면에 반영한다. 콜백은 메인 큐에서 온다.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                // 추적하는 동안에는 화면이 추적을 따라가며 시각을 직접 정한다.
                guard self.analysisProgress == nil else { return }
                // 영상을 닫은 뒤에 늦게 온 값은 버린다. 새 문서의 시간 표시가 0으로 남아야 한다.
                guard self.videoURL != nil else { self.currentTime = 0; return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                self.isPlaying = self.player.rate != 0
                self.skipUntrackedWhilePlaying()
            }
        }
    }

    // 플레이어의 시각(CMTime)과 코어의 시각을 서로 바꾼다. 플레이어는 앱의 화면 기술이므로 변환도 앱이 한다.
    private static func playerTime(_ time: VideoTimestamp) -> CMTime { CMTime(value: time.value, timescale: time.timescale) }
    private static func timestamp(_ time: CMTime) -> VideoTimestamp? {
        time.isNumeric && time.timescale > 0 ? VideoTimestamp(value: time.value, timescale: time.timescale) : nil
    }

    // MARK: 불러오기

    /// 영상이나 편집 문서(.fancam)를 연다.
    func open(_ url: URL) async {
        if url.pathExtension.lowercased() == FanCamProject.fileExtension {
            await openDocument(url)
        } else if ports.importer.needsImport(url) {
            importVideo(url)
        } else {
            await openVideo(url, restoring: nil, documentURL: nil)
        }
    }

    /// AVFoundation이 읽지 못하는 영상(MKV 등)을 MP4로 바꾼 뒤 연다. 이미 바꾼 파일이 있으면 바로 연다.
    /// `folder`를 주면 변환한 영상을 그 폴더에 두고, 연 뒤에 임시 이름의 새 팬캠 문서를 만든다.
    private func importVideo(_ source: URL, into folder: URL? = nil) {
        guard importProgress == nil else { return }
        cancelAnalysis()
        player.pause()
        let importer = ports.importer
        importProgress = 0
        status = "\(source.lastPathComponent)을 변환하는 중입니다."
        importTask = Task {
            // 창이 가려지거나 앱이 뒤에 있어도 일을 늦추지 않게 한다(App Nap). 끝나면 푼다.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "영상 가져오기")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                if let summary = await importer.summary(for: source) { status = "\(source.lastPathComponent)을 가져오는 중: \(summary)." }
                let converted = try await importer.importVideo(source, into: folder) { [weak self] value in
                    Task { @MainActor in if self?.importProgress != nil { self?.importProgress = value } }
                }
                importProgress = nil
                importTask = nil
                await openVideo(converted, restoring: nil, documentURL: nil, fresh: folder != nil)
                if videoURL == converted {
                    if let folder {
                        beginProvisionalDocument(in: folder)
                    } else {
                        status = "변환한 영상을 열었습니다: \(converted.path). " + status
                    }
                }
            } catch is CancellationError {
                importProgress = nil
                importTask = nil
                status = "가져오기를 취소했습니다."
            } catch {
                importProgress = nil
                importTask = nil
                status = "가져오지 못했습니다: \(error.localizedDescription)"
            }
        }
    }

    func cancelImport() {
        importTask?.cancel()
    }

    /// 편집 문서를 연다. 영상을 찾지 못하면 `locate`로 사용자에게 위치를 묻는다.
    func openDocument(_ url: URL, locate: ((String) -> URL?)? = nil) async {
        do {
            let project = try ports.projects.load(from: url)
            guard let video = ports.projects.resolveVideo(of: project, documentURL: url) ?? locate?(URL(fileURLWithPath: project.videoPath).lastPathComponent) else {
                status = "문서의 영상을 찾지 못했습니다: \(project.videoPath)"
                return
            }
            guard project.matches(try ports.fingerprints.fingerprint(of: video)) else {
                status = "\(video.lastPathComponent)은 이 문서를 만든 영상과 다른 파일입니다. 문서를 열지 않았습니다."
                return
            }
            await openVideo(video, restoring: project, documentURL: url)
        } catch {
            status = "문서를 열지 못했습니다: \(error.localizedDescription)"
        }
    }

    /// 지금 작업을 편집 문서로 저장한다. 이후의 편집은 이 문서에도 바로 저장된다.
    func saveDocument(to url: URL, quietly: Bool = false) {
        guard let videoURL, let fingerprint, let sourceSize, let baseEngine else { return }
        let analysis = AnalysisDocument(
            fingerprint: fingerprint, engine: baseEngine, sourceSize: sourceSize,
            seeds: seeds, trajectory: autoTrajectory, manualBoxes: manualBoxes, manualGaps: manualGaps, blanks: blanks)
        let settings = FanCamProject.Settings(
            reframing: reframing, preset: preset.rawValue, trackingInterval: trackingInterval, codec: exportCodec,
            showsTrackingOverlay: showsTrackingOverlay, playsTrackedOnly: playsTrackedOnly,
            exportShortSide: exportResolution.rawValue, exportMaximumFrameRate: exportMaximumFrameRate,
            exportQuality: exportQuality?.rawValue ?? "auto", exportsTrackedOnly: exportsTrackedOnly)
        do {
            try ports.projects.save(FanCamProject(video: videoURL, documentURL: url, analysis: analysis, settings: settings, isProvisional: isProvisionalDocument), to: url)
            documentURL = url
            workFolder = url.deletingLastPathComponent()
            if !quietly { status = "\(url.lastPathComponent)에 저장했습니다." }
        } catch {
            status = "문서를 저장하지 못했습니다: \(error.localizedDescription)"
        }
    }

    /// 창 제목에 쓰는 이름.
    var windowTitle: String {
        if let documentURL, isProvisionalDocument { return documentURL.lastPathComponent + " — 임시 이름" }
        if let documentURL { return documentURL.lastPathComponent }
        if let videoURL { return videoURL.lastPathComponent + " — 저장하지 않은 문서" }
        return "AutoFanCam"
    }

    // MARK: 새 문서와 작업 폴더

    /// 새 문서(⌘N). 지금 작업을 닫고 시작 화면으로 돌아간다. 문서가 있으면 닫기 전에 저장한다.
    func newDocument() {
        guard !isBusy else { return }
        closeCurrentDocument()
        cancelAnalysis()
        player.pause()
        player.replaceCurrentItem(with: nil)
        videoURL = nil
        metadata = nil
        fingerprint = nil
        documentURL = nil
        isProvisionalDocument = false
        workFolder = nil
        currentTime = 0
        isPlaying = false
        detections = []
        seeds = []
        manualBoxes = []
        manualGaps = []
        blanks = []
        pendingBlankStart = nil
        selectedSpan = nil
        isEditingManualBox = false
        isDrawingManualBox = false
        isPickingTarget = false
        timelineZoom = 1
        timelineWindowStart = 0
        setTrajectory(nil)
        status = "새 문서입니다. 작업 폴더를 정하고 동영상을 불러오세요."
    }

    /// 작업 폴더를 정한다. 영상을 불러오기 전에 정한다.
    func chooseWorkFolder(_ folder: URL) {
        guard !isBusy, videoURL == nil else { return }
        do {
            try ports.workFolders.createFolder(folder)
            workFolder = folder
            status = "작업 폴더: \(folder.path). 이제 동영상을 불러오세요."
        } catch {
            status = "작업 폴더를 만들지 못했습니다: \(error.localizedDescription)"
        }
    }

    /// 영상을 작업 폴더로 가져와 새 팬캠을 시작한다.
    ///
    /// MKV·WebM은 MP4로 변환해 작업 폴더에 넣고, 그 밖의 영상은 복사한다. 이미 작업 폴더 안에 있는 영상은 그대로 쓴다.
    /// 원본은 건드리지 않는다. 영상이 열리면 시작한 날짜로 이름을 지은 임시 팬캠 문서를 작업 폴더에 만든다.
    func startWork(with source: URL) {
        guard !isBusy, let folder = workFolder else { return }
        if ports.importer.needsImport(source) {
            importVideo(source, into: folder)
            return
        }
        isCopyingVideo = true
        status = ports.workFolders.contains(source, in: folder)
            ? "\(source.lastPathComponent)을 여는 중입니다."
            : "\(source.lastPathComponent)을 작업 폴더로 복사하는 중입니다."
        Task {
            do {
                // 큰 파일을 다른 디스크로 복사하면 오래 걸리므로 화면을 붙잡지 않는다.
                let store = ports.workFolders
                let copied = try await Task.detached { try store.copyVideo(source, into: folder) }.value
                isCopyingVideo = false
                await openVideo(copied, restoring: nil, documentURL: nil, fresh: true)
                if videoURL == copied { beginProvisionalDocument(in: folder) }
            } catch {
                isCopyingVideo = false
                status = "영상을 작업 폴더로 가져오지 못했습니다: \(error.localizedDescription)"
            }
        }
    }

    /// 열려 있는 영상으로 새 팬캠을 시작한다. 지금 문서는 저장해 그대로 두고, 지정과 추적 결과를 비운 새 문서를 만든다.
    ///
    /// 새 문서는 작업 폴더(없으면 지금 문서나 영상이 있는 폴더)에 임시 이름으로 만든다.
    func startNewFanCam() {
        guard videoURL != nil, !isBusy, let folder = workFolder ?? documentURL?.deletingLastPathComponent() ?? videoURL?.deletingLastPathComponent() else { return }
        closeCurrentDocument()
        player.pause()
        // 먼저 문서에서 손을 뗀다. 그래야 아래에서 비운 내용이 예전 문서에 저장되지 않는다.
        documentURL = nil
        isProvisionalDocument = false
        detections = []
        seeds = []
        manualBoxes = []
        manualGaps = []
        blanks = []
        pendingBlankStart = nil
        selectedSpan = nil
        isEditingManualBox = false
        isDrawingManualBox = false
        isPickingTarget = false
        setTrajectory(nil)
        beginProvisionalDocument(in: folder)
    }

    /// 사용자가 정한 이름으로 저장한다. 임시 이름의 문서면 그 파일의 이름을 바꾼다(임시 파일을 남기지 않는다).
    func saveDocumentAs(_ url: URL) {
        guard videoURL != nil else { return }
        guard isProvisionalDocument, let provisional = documentURL, provisional.standardizedFileURL != url.standardizedFileURL else {
            isProvisionalDocument = false
            saveDocument(to: url)
            return
        }
        isProvisionalDocument = false
        saveDocument(to: provisional, quietly: true)
        do {
            try ports.workFolders.rename(provisional, to: url)
            // 문서가 다른 폴더로 갔으면 영상의 상대 경로가 달라지므로 새 자리에서 다시 쓴다.
            saveDocument(to: url, quietly: true)
            status = "\(url.lastPathComponent)로 저장했습니다(임시 이름 \(provisional.lastPathComponent)을 바꿨습니다)."
        } catch {
            isProvisionalDocument = true
            documentURL = provisional
            status = "문서의 이름을 바꾸지 못했습니다: \(error.localizedDescription)"
        }
    }

    /// 저장할 때 제안할 문서 이름과 폴더.
    var suggestedDocumentURL: URL? {
        guard let videoURL else { return nil }
        let folder = workFolder ?? documentURL?.deletingLastPathComponent() ?? videoURL.deletingLastPathComponent()
        if let documentURL, !isProvisionalDocument { return documentURL }
        return ports.workFolders.suggestedDocumentURL(in: folder, forVideo: videoURL)
    }

    /// 작업 폴더에 임시 이름의 새 팬캠 문서를 만들어 지금 작업을 그 문서에 잇는다.
    private func beginProvisionalDocument(in folder: URL) {
        let url = ports.workFolders.provisionalDocumentURL(in: folder, date: Date())
        isProvisionalDocument = true
        saveDocument(to: url, quietly: true)
        guard documentURL == url else {
            isProvisionalDocument = false
            return
        }
        workFolder = folder
        status = "새 팬캠을 시작했습니다: \(url.lastPathComponent)(임시 이름, 저장하면 이름을 정합니다). 원하는 장면에서 멈추고 '인물 찾기'를 누르세요."
    }

    /// 지금 문서에서 떠나기 전에 정리한다. 내용이 있으면 저장하고, 아무것도 하지 않은 임시 문서는 지운다.
    private func closeCurrentDocument() {
        guard let documentURL else { return }
        if isProvisionalDocument, seeds.isEmpty, manualBoxes.isEmpty, autoTrajectory == nil {
            ports.projects.remove(documentURL)
        } else {
            saveDocument(to: documentURL, quietly: true)
        }
    }

    private func openVideo(_ url: URL, restoring project: FanCamProject?, documentURL: URL?, fresh: Bool = false) async {
        cancelAnalysis()
        closeCurrentDocument()
        do {
            let metadata = try await ports.inspector.metadata(of: url)
            let fingerprint = try ports.fingerprints.fingerprint(of: url)
            if !isTrackerReady {
                detectorName = await ports.tracking.prepare()
                isTrackerReady = true
            }
            self.videoURL = url
            self.metadata = metadata
            self.fingerprint = fingerprint
            self.documentURL = documentURL
            isProvisionalDocument = project?.isProvisional ?? false
            if let documentURL { workFolder = documentURL.deletingLastPathComponent() }
            // '원본 비율'은 영상마다 다르다.
            reframing.aspectRatio = preset.aspectRatio(source: metadata.displaySize)
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            detections = []
            seeds = []
            selectedSpan = nil
            manualBoxes = []
            manualGaps = []
            blanks = []
            pendingBlankStart = nil
            setTrajectory(nil)
            status = "\(url.lastPathComponent)을 열었습니다. 원하는 장면에서 멈추고 '인물 찾기'를 누르세요."

            if let project {
                // 문서의 내용이 캐시보다 우선한다. 문서를 만든 뒤 분석 엔진이 바뀌었어도 저장된 경로는 그대로 쓴다.
                reframing = project.settings.reframing
                if let saved = FramePreset(rawValue: project.settings.preset) { preset = saved }
                reframing = project.settings.reframing
                trackingInterval = project.settings.trackingInterval
                exportCodec = project.settings.codec
                showsTrackingOverlay = project.settings.showsTrackingOverlay
                playsTrackedOnly = project.settings.playsTrackedOnly
                if let side = project.settings.exportShortSide, let saved = ExportResolution(rawValue: side) { exportResolution = saved }
                if let quality = project.settings.exportQuality {
                    exportQuality = ExportConfiguration.Quality(rawValue: quality)
                    exportMaximumFrameRate = project.settings.exportMaximumFrameRate
                }
                exportsTrackedOnly = project.settings.exportsTrackedOnly ?? false
                seeds = project.analysis.seeds
                manualBoxes = project.analysis.manualBoxes ?? []
                manualGaps = project.analysis.manualGaps ?? []
                blanks = project.analysis.blanks ?? []
                setTrajectory(project.analysis.trajectory)
                let first = (seeds + manualBoxes).map(\.timestamp.seconds).min()
                if let first { seek(to: first) }
                status = "\(documentURL?.lastPathComponent ?? "문서")를 열었습니다(지정 \(seeds.count)곳, 수동 박스 \(manualBoxes.count)개)."
                saveCurrentDocument()
            } else if !fresh, let baseEngine, let saved = ports.analysisCache.load(fingerprint: fingerprint, engine: baseEngine) {
                seeds = saved.seeds
                manualBoxes = saved.manualBoxes ?? []
                manualGaps = saved.manualGaps ?? []
                blanks = saved.blanks ?? []
                setTrajectory(saved.trajectory)
                if let first = seeds.first {
                    seek(to: first.timestamp.seconds)
                    status = "저장된 분석 결과를 불러왔습니다(지정 \(seeds.count)곳)."
                }
            }
        } catch {
            status = "열지 못했습니다: \(error.localizedDescription)"
        }
    }

    // MARK: 재생과 이동

    func togglePlay() {
        guard videoURL != nil, analysisProgress == nil else { return }
        if player.rate != 0 {
            player.pause()
        } else {
            detections = []
            isPickingTarget = false
            isDrawingManualBox = false
            // 추적된 구간만 재생하는 설정이면 추적된 곳에서 시작한다.
            if playsTrackedOnly, !trackedSpans.isEmpty, !isCurrentTimeTracked {
                let start = trackedSpans.first { $0.lowerBound > currentTime } ?? trackedSpans[0]
                player.seek(to: CMTime(seconds: start.lowerBound, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player.play()
        }
        isPlaying = player.rate != 0
    }

    func seek(to seconds: Double) {
        // 추적하는 동안에는 화면이 추적을 따라가므로 직접 이동하지 않는다.
        guard videoURL != nil, analysisProgress == nil else { return }
        detections = []
        isPickingTarget = false
        isDrawingManualBox = false
        let clamped = min(max(0, seconds), duration)
        currentTime = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(frames: Int) {
        guard videoURL != nil, analysisProgress == nil else { return }
        player.pause()
        detections = []
        isPickingTarget = false
        isDrawingManualBox = false
        player.currentItem?.step(byCount: frames)
    }

    /// 현재 위치에서 주어진 초만큼 이동한다. 재생 중이면 계속 재생한다.
    func skip(seconds: Double) {
        seek(to: currentTime + seconds)
    }

    /// 지정한 곳의 프레임으로 간다. 타임라인 위의 표시를 눌렀을 때 쓴다.
    func jump(to seconds: Double) {
        guard analysisProgress == nil else { return }
        player.pause()
        seek(to: seconds)
    }

    /// 현재 위치 다음(또는 이전)의 추적이 끊긴 구간으로 간다.
    func jumpToFailure(forward: Bool) {
        let starts = failures.map(\.span.start.seconds)
        let target = forward ? starts.first { $0 > currentTime + 0.05 } : starts.last { $0 < currentTime - 0.05 }
        if let target {
            player.pause()
            seek(to: target)
        }
    }

    // MARK: 대상 선택

    /// 현재 프레임에서 인물을 검출해 고를 수 있게 한다.
    func detectPeople() async {
        guard let videoURL, isTrackerReady, let metadata, !isDetecting else { return }
        player.pause()
        isDrawingManualBox = false
        isDetecting = true
        defer { isDetecting = false }
        do {
            // 화면에 보이는 프레임과 같은 프레임을 읽도록 반 프레임만큼 앞에서 찾는다.
            let halfFrame = 0.5 / max(metadata.nominalFrameRate, 1)
            let time = player.currentTime().seconds
            guard let people = try await ports.tracking.detectPeople(in: videoURL, atOrAfter: max(0, time - halfFrame)) else {
                status = "이 위치에는 프레임이 없습니다."
                return
            }
            let found = people.detections
            // 읽은 프레임과 화면의 프레임을 정확히 맞춘다.
            await player.seek(to: Self.playerTime(people.timestamp), toleranceBefore: .zero, toleranceAfter: .zero)
            currentTime = people.timestamp.seconds
            detectionTimestamp = people.timestamp
            detections = found
            isPickingTarget = true
            status = found.isEmpty
                ? "이 프레임에서 인물을 찾지 못했습니다. 따라갈 사람 위에 직접 박스를 끌어 그리세요."
                : "\(found.count)명을 찾았습니다. 따라갈 사람을 클릭하세요. 박스가 없는 사람은 직접 끌어 그리면 됩니다."
        } catch {
            status = "검출하지 못했습니다: \(error.localizedDescription)"
        }
    }

    /// 검출된 인물을 추적 대상으로 지정한다.
    func select(_ detection: PersonDetection) {
        select(box: detection.boundingBox)
    }

    /// 박스를 추적 대상으로 지정하고 추적한다. 검출되지 않은 사람은 화면에 직접 그린 박스로 지정한다.
    ///
    /// 현재 프레임에서 미래 쪽(다음 지정 지점이나 영상 끝까지)을 먼저 추적하고, 이어서 과거 쪽을 추적한다.
    /// 과거 쪽은 대상을 놓치면 거기서 끝내며 이전 지정 지점을 넘어가지 않는다.
    func select(box: PixelRect) {
        guard let videoURL, isTrackerReady, let metadata, let timestamp = detectionTimestamp, analysisProgress == nil else { return }
        let seed = TrackingSeed(timestamp: timestamp, box: box)
        let previousSeedTime = seeds.map(\.timestamp).filter { $0 < timestamp }.max()
        seeds.removeAll { $0.timestamp == timestamp }
        seeds.append(seed)
        seeds.sort { $0.timestamp < $1.timestamp }
        detections = []
        isPickingTarget = false
        // 고른 구간 안에서 지정했으면 그 구간만 다시 추적한다. 미래 쪽은 구간의 끝까지, 과거 쪽은 구간의 시작까지다.
        let segment = selectedSpan.flatMap { $0.lowerBound - 0.05 <= timestamp.seconds && timestamp.seconds <= $0.upperBound + 0.05 ? $0 : nil }
        let forwardSpan: TimeSpan
        let earliest: VideoTimestamp
        if let segment {
            // 구간의 마지막 프레임까지 들어가도록 끝을 조금 넘긴다.
            let end = min(metadata.duration, VideoTimestamp(seconds: segment.upperBound + 0.02, timescale: 60000))
            forwardSpan = TimeSpan(start: timestamp, end: max(end, timestamp))
            earliest = VideoTimestamp(seconds: max(0, segment.lowerBound), timescale: 60000)
        } else {
            forwardSpan = seeds.span(of: seed, end: metadata.duration)
            earliest = previousSeedTime ?? VideoTimestamp(value: 0, timescale: timestamp.timescale)
        }
        let tracking = ports.tracking
        let interval = trackingInterval
        let stop = StopFlag()
        stopFlag = stop
        analysisProgress = 0
        analysisPhase = "미래 쪽 추적"
        liveBox = seed.box
        liveLost = false
        status = String(format: "%.1f초부터 %.1f초까지 추적하는 중입니다. 잘못 따라가면 '여기서 멈춤'을 누르세요.", forwardSpan.start.seconds, forwardSpan.end.seconds)

        analysisTask = Task { [weak self] in
            // 창이 가려지거나 앱이 뒤에 있어도 일을 늦추지 않게 한다(App Nap). 끝나면 푼다.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "인물 추적")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                // 추적 함수는 메인 액터에 묶이지 않아 메인 액터 밖에서 돈다. 진행 상황만 메인 액터로 보낸다.
                let report: TrackingProgress = { value, time, box in
                    Task { @MainActor in self?.updateAnalysisProgress(value, time: time, box: box) }
                }
                // 1. 미래 쪽
                let forward = try await tracking.trackForward(seed: seed, in: forwardSpan, video: videoURL, sampleInterval: interval, stop: stop, progress: report)
                guard let self else { return }
                self.merge(forward, from: seed)
                self.saveCurrentDocument()

                // 2. 과거 쪽. 사용자가 멈췄으면 하지 않는다.
                var backwardSeconds = 0.0
                if !stop.isStopped, seed.timestamp > earliest {
                    self.analysisProgress = 0
                    self.analysisPhase = "과거 쪽 추적"
                    self.status = "지정한 프레임에서 과거 쪽으로 추적하는 중입니다."
                    let backward = try await tracking.trackBackward(seed: seed, to: earliest, video: videoURL, sampleInterval: interval, stop: stop, progress: report)
                    self.merge(backward, from: seed)
                    self.saveCurrentDocument()
                    backwardSeconds = backward.covered.duration
                }

                self.finishAnalysis()
                self.seek(to: stop.isStopped ? forward.covered.end.seconds : seed.timestamp.seconds)
                let lost = forward.trajectory.failures.reduce(0.0) { $0 + min($1.span.end, forward.covered.end).seconds(since: $1.span.start) }
                if stop.isStopped {
                    self.status = "멈췄습니다. 여기까지의 추적은 남겼습니다. '인물 찾기'로 올바른 사람을 다시 지정하세요."
                } else if lost > 0.5 {
                    self.status = String(format: "추적을 마쳤습니다(과거 쪽 %.1f초 포함). 미래 쪽에서 %.0f초 동안 대상을 놓쳤습니다. 빨간 구간에서 다시 지정하면 이어집니다.", backwardSeconds, lost)
                } else {
                    self.status = String(format: "추적을 마쳤습니다(과거 쪽 %.1f초 포함).", backwardSeconds)
                }
            } catch is CancellationError {
                self?.finishAnalysis()
                self?.status = "추적을 취소했습니다."
            } catch {
                self?.finishAnalysis()
                // Core ML은 취소를 자기 오류로 알린다. 작업이 취소됐으면 취소로 본다.
                self?.status = Task.isCancelled ? "추적을 취소했습니다." : "추적하지 못했습니다: \(error.localizedDescription)"
            }
        }
    }

    /// 처리한 구간만 기존 경로에 끼워 넣는다.
    private func merge(_ output: TrackingSegment, from seed: TrackingSeed) {
        guard output.covered.end > output.covered.start else { return }
        // 새로 추적한 곳에 있던 예전 지정 지점은 결과가 덮였으므로 지운다.
        seeds.removeAll { $0 != seed && output.covered.contains($0.timestamp) }
        // 새로 추적한 곳에 있던 '지운 수동 구간'은 뜻이 없어졌으므로 푼다.
        manualGaps.removeAll { $0.start < output.covered.end && $0.end > output.covered.start }
        let base = autoTrajectory ?? TrackingTrajectory(target: output.trajectory.target)
        setTrajectory(base.replacing(output.covered, with: output.trajectory))
    }

    private func finishAnalysis() {
        // 구간의 경계가 바뀌었을 수 있으므로 선택을 푼다.
        selectedSpan = nil
        analysisProgress = nil
        analysisPhase = ""
        stopFlag = nil
        endLive()
    }

    // MARK: 수동 박스

    /// 현재 프레임에 수동 박스를 그릴 수 있게 한다. 대상이 가려져 추적되지 않는 구간에 쓴다.
    func beginManualBox() {
        guard videoURL != nil, analysisProgress == nil else { return }
        player.pause()
        detections = []
        isPickingTarget = false
        // 이미 수동 박스가 있는 프레임이면 그것을 고친다.
        if manualBoxAtCurrentTime != nil {
            isEditingManualBox = true
            status = "이 프레임의 수동 박스를 골랐습니다. 점을 끌어 크기를 바꾸고, 가운데 점으로 옮기세요."
            return
        }
        // 추적 상자가 있는 프레임이면 그 상자를 수동 박스로 만들어 바로 고칠 수 있게 한다.
        if let box = currentBox {
            addManualBox(box)
            if manualBoxAtCurrentTime != nil {
                isEditingManualBox = true
                status = "추적 상자를 수동 박스로 만들었습니다. 점을 끌어 크기를 바꾸고, 가운데 점으로 옮기세요. 그대로 두려면 이 위치에서 수동 박스를 지우세요."
            }
            return
        }
        isDrawingManualBox = true
        status = "대상이 있는 자리에 박스를 끌어 그리세요. 주황색 점선(마지막 추적 상자)을 클릭하면 그 자리를 그대로 씁니다."
    }

    /// 현재 프레임에 수동 박스를 더한다. 수동 박스는 키프레임이다. 다른 수동 박스와의 사이는 위치와 크기가 시간에 비례해 이어지고,
    /// 가까운(10초 이내) 추적 결과와도 이어진다.
    func addManualBox(_ box: PixelRect) {
        guard let time = Self.timestamp(player.currentTime()), analysisProgress == nil else { return }
        // 영상 밖으로 나간 부분은 잘라 낸다. 화면의 여백까지 끌어 그려도 박스는 영상 안에 남는다.
        var box = box
        if let sourceSize {
            let minX = max(0, box.x), minY = max(0, box.y)
            let maxX = min(sourceSize.width, box.maxX), maxY = min(sourceSize.height, box.maxY)
            guard maxX - minX >= 2, maxY - minY >= 2 else {
                status = "박스가 영상 밖에 있습니다. 영상 안에서 다시 그리세요."
                return
            }
            box = PixelRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        manualBoxes.removeAll { abs($0.timestamp.seconds(since: time)) < 0.02 }
        // 지운 구간 안에 다시 박스를 두면 그 구간을 다시 잇는다.
        manualGaps.removeAll { $0.start.seconds - 0.02 <= time.seconds && time.seconds <= $0.end.seconds + 0.02 }
        manualBoxes.append(TrackingSeed(timestamp: time, box: box))
        manualBoxes.sort { $0.timestamp < $1.timestamp }
        isDrawingManualBox = false
        setTrajectory(autoTrajectory)
        saveCurrentDocument()
        status = String(
            format: "%.2f초에 수동 박스를 더했습니다(모두 %d개). 수동 박스끼리는 그 사이를 자동으로 이어 줍니다. 다른 프레임으로 가서 박스를 더 그리세요.",
            time.seconds, manualBoxes.count)
    }

    /// 크롭 영역을 끌어 옮길 수 있는지. 멈춰 있고 다른 지정을 하는 중이 아닐 때만 된다.
    var canMoveCrop: Bool {
        analysisProgress == nil && !isPlaying && !isPickingTarget && !isDrawingManualBox && detections.isEmpty
    }

    /// 크롭 영역을 원본 픽셀로 (dx, dy)만큼 옮긴 자리를 이 프레임의 화면으로 정한다.
    /// 옮긴 영역의 가운데에 수동 박스를 두어 저장하므로, 다른 수동 박스와 같은 규칙으로 앞뒤가 이어진다.
    func moveCrop(dx: Double, dy: Double) {
        guard canMoveCrop, let crop = currentCrop, let sourceSize else { return }
        let moved = PixelRect(x: crop.x + dx, y: crop.y + dy, width: crop.width, height: crop.height).moved(inside: sourceSize)
        let scale = 1 + 2 * (reframing.personMargin ?? 0)
        // 추적 상자가 있으면 그 크기를 유지하고, 없으면 크롭 영역에서 여백을 뺀 크기로 만든다.
        let size = currentBox.map { ($0.width, $0.height) } ?? (moved.width / scale, moved.height / scale)
        let centerY = reframing.personMargin == nil ? moved.midY + size.1 * (0.5 - reframing.verticalAnchor) : moved.midY
        addManualBox(PixelRect(x: moved.midX - size.0 / 2, y: centerY - size.1 / 2, width: size.0, height: size.1))
        status = String(format: "%.2f초의 화면을 직접 정했습니다(수동 박스로 저장). 되돌리려면 이 위치에서 수동 박스를 지우세요.", currentTime)
    }

    /// 지금 보이는 프레임에 있는 수동 박스. 반 프레임 안에 있는 것만 본다.
    var manualBoxAtCurrentTime: TrackingSeed? {
        let rate = metadata?.nominalFrameRate ?? 30
        let tolerance = 0.5 / (rate > 0 ? rate : 30)
        return manualBoxes
            .min { abs($0.timestamp.seconds - currentTime) < abs($1.timestamp.seconds - currentTime) }
            .flatMap { abs($0.timestamp.seconds - currentTime) <= tolerance ? $0 : nil }
    }

    /// 수동 박스의 크기와 위치를 바꾼다. 시각은 그대로 둔다.
    func updateManualBox(_ seed: TrackingSeed, to box: PixelRect) {
        guard analysisProgress == nil, let sourceSize, let index = manualBoxes.firstIndex(of: seed) else { return }
        // 원본 안으로 자른다.
        let minX = max(0, box.x), minY = max(0, box.y)
        let maxX = min(sourceSize.width, box.x + box.width), maxY = min(sourceSize.height, box.y + box.height)
        guard maxX - minX >= 4, maxY - minY >= 4 else { return }
        manualBoxes[index] = TrackingSeed(timestamp: seed.timestamp, box: PixelRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        setTrajectory(autoTrajectory)
        saveCurrentDocument()
        status = String(format: "%.2f초의 수동 박스를 고쳤습니다.", seed.timestamp.seconds)
    }

    /// 수동 박스 하나를 지운다.
    func removeManualBox(_ seed: TrackingSeed) {
        guard analysisProgress == nil, manualBoxes.contains(seed) else { return }
        manualBoxes.removeAll { $0 == seed }
        dropGaps(touching: seed.timestamp)
        isEditingManualBox = false
        setTrajectory(autoTrajectory)
        saveCurrentDocument()
        status = String(format: "%.2f초의 수동 박스를 지웠습니다(남은 것 %d개).", seed.timestamp.seconds, manualBoxes.count)
    }

    /// 현재 위치에서 가장 가까운 수동 박스(0.5초 이내)를 지운다.
    func removeNearestManualBox() {
        guard let nearest = manualBoxes.min(by: { abs($0.timestamp.seconds - currentTime) < abs($1.timestamp.seconds - currentTime) }),
              abs(nearest.timestamp.seconds - currentTime) <= 0.5 else {
            status = "이 위치 근처(0.5초 이내)에는 수동 박스가 없습니다."
            return
        }
        manualBoxes.removeAll { $0 == nearest }
        dropGaps(touching: nearest.timestamp)
        setTrajectory(autoTrajectory)
        saveCurrentDocument()
        status = String(format: "%.2f초의 수동 박스를 지웠습니다.", nearest.timestamp.seconds)
    }

    /// 끝이 그 수동 박스인 '지운 구간'을 푼다. 박스가 없어지면 그 구간의 끝이 사라지기 때문이다.
    private func dropGaps(touching time: VideoTimestamp) {
        manualGaps.removeAll { abs($0.start.seconds(since: time)) < 0.02 || abs($0.end.seconds(since: time)) < 0.02 }
    }

    var hasManualBoxNearby: Bool { manualBoxes.contains { abs($0.timestamp.seconds - currentTime) <= 0.5 } }

    private func saveCurrentDocument() {
        if let engine { saveDocument(engine: engine) }
    }

    /// 추적이 끊긴 구간에서 참고로 보여 주는, 그 전에 마지막으로 추적한 상자.
    var lastTrackedBox: PixelRect? {
        guard analysisProgress == nil, isCurrentTimeInFailure || isDrawingManualBox, !isCurrentTimeTracked,
              let trajectory, !observationTimes.isEmpty else { return nil }
        guard let index = observationTimes.lastIndex(where: { $0 <= currentTime + 0.001 }) else { return nil }
        return trajectory.observations[index].boundingBox
    }

    /// 타임라인을 클릭했을 때 그 자리의 구간을 고른다.
    ///
    /// - 끊긴 구간(빨강)이면 그 구간을 고르고 첫 프레임으로 간다.
    /// - 추적된 구간(초록)이면 그 구간을 고른다. 위치는 클릭한 곳 그대로다.
    /// - 그 밖이면 선택을 푼다.
    /// 고른 구간 안에서 대상을 지정하면 그 구간만 정방향과 역방향으로 다시 추적한다.
    ///
    /// - Parameter prefersManual: 타임라인의 위 줄(수동)을 눌렀으면 참이다. 수동 구간이 자동 추적 구간과 겹친 곳에서 수동 구간을 고른다.
    func selectSegment(at seconds: Double, prefersManual: Bool = false) {
        guard analysisProgress == nil else { return }
        if let blank = blankSpans.first(where: { $0.lowerBound <= seconds && seconds <= $0.upperBound }) {
            player.pause()
            selectedSpan = blank
            selectedSpanKind = .blank
            status = String(format: "공백 %.2f~%.2f초를 골랐습니다. 이 구간은 결과에 넣지 않습니다. 공백을 지우면 이 구간의 추적 결과가 다시 쓰입니다.", blank.lowerBound, blank.upperBound)
        } else if prefersManual, let span = manualSpans.first(where: { $0.lowerBound <= seconds && seconds <= $0.upperBound }) {
            selectManualSegment(in: span, at: seconds)
        } else if let failure = failures.first(where: { $0.span.start.seconds <= seconds && seconds < $0.span.end.seconds }) {
            player.pause()
            seek(to: failure.span.start.seconds)
            selectedSpan = failure.span.start.seconds...failure.span.end.seconds
            selectedSpanKind = .failure
            status = String(
                format: "끊긴 구간 %.2f~%.2f초를 골랐습니다. 주황색 점선이 마지막 추적 상자입니다. '인물 찾기'로 지정하면 이 구간만 추적하고, '수동 박스'로 직접 그릴 수도 있습니다.",
                failure.span.start.seconds, failure.span.end.seconds)
        } else if let span = autoSpans.first(where: { $0.lowerBound <= seconds && seconds <= $0.upperBound }) {
            // 자동 추적 구간. 수동 박스가 대신한 곳을 눌러도 그 아래의 추적 구간을 고른다.
            player.pause()
            selectedSpan = span
            selectedSpanKind = .tracked
            status = String(
                format: "추적 구간 %.2f~%.2f초를 골랐습니다. 포커스가 틀린 프레임으로 가서 '인물 찾기'로 다시 지정하면 이 구간만 앞뒤로 다시 추적합니다. 필요 없으면 타임라인 아래에서 구간을 지웁니다.",
                span.lowerBound, span.upperBound)
        } else if let span = manualSpans.first(where: { $0.lowerBound <= seconds && seconds <= $0.upperBound }) {
            selectManualSegment(in: span, at: seconds)
        } else {
            selectedSpan = nil
            selectedSpanKind = nil
        }
    }

    /// 수동 구간에서 `seconds`가 놓인 마디를 고른다. 마디는 앞뒤의 수동 박스(없으면 구간의 끝) 사이다.
    private func selectManualSegment(in span: ClosedRange<Double>, at seconds: Double) {
        var anchors = [span.lowerBound] + manualBoxes(in: span).map(\.timestamp.seconds) + [span.upperBound]
        anchors = anchors.sorted().reduce(into: [Double]()) { result, value in
            if let last = result.last, value - last < 0.001 { return }
            result.append(value)
        }
        var segment = span
        if anchors.count >= 2 {
            let index = min(max(anchors.lastIndex(where: { $0 <= seconds + 0.0005 }) ?? 0, 0), anchors.count - 2)
            segment = anchors[index]...anchors[index + 1]
        }
        player.pause()
        selectedSpan = segment
        selectedSpanKind = .manual
        status = segment.upperBound - segment.lowerBound < 0.001
            ? String(format: "%.2f초의 수동 박스를 골랐습니다. 앞뒤와 이어지지 않은 박스입니다.", segment.lowerBound)
            : String(format: "수동 구간 %.2f~%.2f초를 골랐습니다. 앞뒤의 수동 박스 사이입니다. 지우면 이 사이만 끊긴 구간이 되고 양 끝의 수동 박스는 남습니다.", segment.lowerBound, segment.upperBound)
    }

    /// 구간 안에 있는 수동 박스.
    func manualBoxes(in span: ClosedRange<Double>) -> [TrackingSeed] {
        manualBoxes.filter { span.lowerBound - 0.001 <= $0.timestamp.seconds && $0.timestamp.seconds <= span.upperBound + 0.001 }
    }

    /// 고른 구간을 지운다.
    ///
    /// - 추적 구간이면 그 구간의 자동 추적 결과와 그 안의 지정 지점을 지운다. 수동 박스는 남는다.
    /// - 수동 구간이면 고른 마디(앞뒤 수동 박스 사이)만 잇지 않게 해 끊긴 구간으로 바꾼다. 양 끝의 수동 박스와 자동 추적 결과는 남는다.
    ///   앞뒤와 이어지지 않은 수동 박스 하나를 골랐으면 그 박스를 지운다.
    /// - 끊긴 구간은 지울 것이 없다.
    func deleteSelectedSpan() {
        guard analysisProgress == nil, let span = selectedSpan, let kind = selectedSpanKind else { return }
        switch kind {
        case .tracked:
            guard let auto = autoTrajectory else { return }
            // 구간의 끝 관측까지 지우도록 조금 넓힌다. TimeSpan은 끝을 포함하지 않는다.
            let range = TimeSpan(
                start: VideoTimestamp(seconds: span.lowerBound - 0.0005, timescale: 60000),
                end: VideoTimestamp(seconds: span.upperBound + 0.0005, timescale: 60000))
            let removedSeeds = seeds.filter { range.contains($0.timestamp) }.count
            seeds.removeAll { range.contains($0.timestamp) }
            selectedSpan = nil
            selectedSpanKind = nil
            setTrajectory(auto.removing(range))
            saveCurrentDocument()
            status = String(format: "추적 구간 %.2f~%.2f초(%.2f초)를 지웠습니다. ", span.lowerBound, span.upperBound, span.upperBound - span.lowerBound)
                + (removedSeeds > 0 ? "그 안의 지정 \(removedSeeds)곳도 함께 지웠고 수동 박스는 그대로입니다." : "수동 박스는 그대로입니다.")
        case .manual:
            selectedSpan = nil
            selectedSpanKind = nil
            isEditingManualBox = false
            if span.upperBound - span.lowerBound < 0.001 {
                // 이어진 곳이 없는 박스 하나.
                let boxes = manualBoxes(in: span)
                manualBoxes.removeAll { boxes.contains($0) }
                boxes.forEach { dropGaps(touching: $0.timestamp) }
                setTrajectory(autoTrajectory)
                saveCurrentDocument()
                status = String(format: "%.2f초의 수동 박스를 지웠습니다.", span.lowerBound)
            } else {
                manualGaps.append(TimeSpan(
                    start: VideoTimestamp(seconds: span.lowerBound, timescale: 60000), end: VideoTimestamp(seconds: span.upperBound, timescale: 60000)))
                setTrajectory(autoTrajectory)
                saveCurrentDocument()
                status = String(format: "수동 구간 %.2f~%.2f초를 지웠습니다. 이 사이는 끊긴 구간(빨강)이 됐고 양 끝의 수동 박스는 그대로입니다. 이 구간에 수동 박스를 다시 두면 이어집니다.", span.lowerBound, span.upperBound)
            }
        case .blank:
            blanks.removeAll { abs($0.start.seconds - span.lowerBound) < 0.001 && abs($0.end.seconds - span.upperBound) < 0.001 }
            selectedSpan = nil
            selectedSpanKind = nil
            setTrajectory(autoTrajectory)
            saveCurrentDocument()
            status = String(format: "공백 %.2f~%.2f초를 지웠습니다. 이 구간의 추적 결과를 다시 씁니다.", span.lowerBound, span.upperBound)
        case .failure:
            break
        }
    }

    // MARK: 공백

    /// 지금 위치에 '공백 시작'을 넣는다. '공백 끝'을 넣기 전까지는 표시만 한다.
    func markBlankStart() {
        guard videoURL != nil, !isBusy else { return }
        player.pause()
        pendingBlankStart = currentTime
        status = String(format: "%.2f초에 공백 시작을 넣었습니다. 공백을 끝낼 프레임으로 가서 '공백 끝'을 넣으세요.", currentTime)
    }

    /// 지금 위치에 '공백 끝'을 넣는다. '공백 시작'부터 여기까지가 공백이 된다.
    ///
    /// '공백 시작'이 없으면 지금 위치가 든 추적 구간의 처음부터 여기까지를 공백으로 한다.
    /// 두 표시의 순서가 바뀌어 있어도 그 사이를 공백으로 한다.
    func markBlankEnd() {
        guard videoURL != nil, !isBusy else { return }
        player.pause()
        let now = currentTime
        let other: Double
        if let pendingBlankStart {
            other = pendingBlankStart
        } else if let span = trackedSpans.first(where: { $0.lowerBound - 0.05 <= now && now <= $0.upperBound + 0.05 }), now - span.lowerBound > 0.001 {
            // 바로 앞에 공백이 맞닿아 있으면 그 공백의 끝에서 잇는다. 사이에 틈이 남지 않게 한다.
            other = blankSpans.last(where: { $0.upperBound <= span.lowerBound && span.lowerBound - $0.upperBound < 0.05 })?.upperBound ?? span.lowerBound
        } else {
            status = "공백 시작이 없습니다. 공백을 시작할 프레임에서 '공백 시작'을 먼저 넣으세요."
            return
        }
        let low = min(other, now), high = max(other, now)
        guard high - low > 0.001 else {
            status = "공백 시작과 같은 프레임입니다. 다른 프레임에서 '공백 끝'을 넣으세요."
            return
        }
        // 양 끝 프레임이 공백에 들게 반 밀리초씩 넓힌다. 시각을 반올림해도 끝 프레임이 빠지지 않고, 맞닿은 공백이 하나로 합쳐진다.
        let added = TimeSpan(
            start: VideoTimestamp(seconds: max(0, low - 0.0005), timescale: 60000), end: VideoTimestamp(seconds: high + 0.0005, timescale: 60000))
        // 겹치는 공백은 하나로 합친다.
        blanks = (blanks + [added]).merged()
        let usedPending = pendingBlankStart != nil
        pendingBlankStart = nil
        selectedSpan = nil
        setTrajectory(autoTrajectory)
        saveCurrentDocument()
        status = String(
            format: usedPending ? "%.2f~%.2f초를 공백으로 했습니다(%.2f초). 이 구간은 결과에 넣지 않습니다." : "공백 시작이 없어 추적 구간의 처음부터 %.2f~%.2f초를 공백으로 했습니다(%.2f초).",
            low, high, high - low)
    }

    /// 넣어 둔 '공백 시작'을 거둔다.
    func cancelPendingBlank() {
        guard pendingBlankStart != nil else { return }
        pendingBlankStart = nil
        status = "공백 시작을 거뒀습니다."
    }

    func clearSelectedSpan() {
        selectedSpanKind = nil
        selectedSpan = nil
    }

    /// 추적을 멈춘다. 그때까지의 결과는 남는다.
    func stopAnalysis() {
        stopFlag?.stop()
    }

    func cancelAnalysis() {
        analysisTask?.cancel()
    }

    private func updateAnalysisProgress(_ value: Double, time: VideoTimestamp, box: PixelRect?) {
        // 끝났거나 취소된 뒤에 늦게 도착한 값은 버린다.
        guard analysisProgress != nil else { return }
        analysisProgress = value
        pendingLive = (time, box)
        followLive()
    }

    /// 추적이 처리한 가장 최근 프레임으로 화면을 옮기고 그 프레임의 박스를 보여 준다.
    ///
    /// 이동은 한 번에 하나만 한다. 이동하는 동안 추적이 더 나아가면 끝난 뒤 가장 최근 프레임으로 다시 간다.
    /// 그래서 화면은 추적보다 조금 늦지만, 보이는 프레임과 박스는 항상 같은 프레임의 것이다.
    private func followLive() {
        guard !isFollowingLive, let next = pendingLive else { return }
        pendingLive = nil
        isFollowingLive = true
        Task {
            await player.seek(to: Self.playerTime(next.time), toleranceBefore: .zero, toleranceAfter: .zero)
            isFollowingLive = false
            guard analysisProgress != nil else { return }
            currentTime = next.time.seconds
            liveBox = next.box
            liveLost = next.box == nil
            followLive()
        }
    }

    private func endLive() {
        pendingLive = nil
        liveBox = nil
        liveLost = false
    }

    /// 지정과 추적 결과를 모두 지운다.
    func reset() {
        cancelAnalysis()
        seeds = []
        detections = []
        manualBoxes = []
        manualGaps = []
        blanks = []
        pendingBlankStart = nil
        setTrajectory(nil)
        if let fingerprint, let baseEngine, let sourceSize {
            try? ports.analysisCache.save(AnalysisDocument(fingerprint: fingerprint, engine: baseEngine, sourceSize: sourceSize))
        }
        if let documentURL { saveDocument(to: documentURL, quietly: true) }
        status = "지정을 모두 지웠습니다."
    }

    private func saveDocument(engine: EngineVersion) {
        guard let fingerprint, let sourceSize else { return }
        do {
            try ports.analysisCache.save(AnalysisDocument(fingerprint: fingerprint, engine: engine, sourceSize: sourceSize, seeds: seeds, trajectory: autoTrajectory, manualBoxes: manualBoxes, manualGaps: manualGaps, blanks: blanks))
        } catch {
            status = "분석 결과를 저장하지 못했습니다: \(error.localizedDescription)"
        }
        // 문서가 있으면 편집할 때마다 문서에도 저장한다.
        if let documentURL { saveDocument(to: documentURL, quietly: true) }
    }

    private func setTrajectory(_ value: TrackingTrajectory?) {
        autoTrajectory = value
        // 수동 박스를 키프레임으로 삼아 그 사이를 채운다. 간격은 추적 간격과 맞춘다.
        let merged = value ?? manualBoxes.first.map {
            TrackingTrajectory(target: TrackingTarget(trackID: 0, selectedAt: $0.timestamp, initialBox: $0.box))
        }
        trajectory = merged?.filling(with: manualBoxes, interval: trackingInterval > 0 ? trackingInterval : 0.1, gaps: manualGaps).excluding(blanks)
        // 화면에 쓰는 시각 목록은 수동 박스까지 채운 경로에서 만든다. 자동 추적 결과만 쓰면 수동 구간이 보이지 않는다.
        observationTimes = trajectory?.observations.map(\.timestamp.seconds) ?? []
        // 관측 사이가 추적 간격보다 뚜렷하게 넓게 비면 다른 구간으로 본다.
        var spans: [ClosedRange<Double>] = []
        for time in observationTimes {
            // 짧은 공백도 구간을 가른다. 앞 관측과 이 관측 사이에 공백이 있으면 잇지 않는다.
            if let last = spans.last, time - last.upperBound <= Self.maximumObservationGap,
               !blankSpans.contains(where: { last.upperBound < $0.lowerBound && $0.upperBound < time }) {
                spans[spans.count - 1] = last.lowerBound...time
            } else {
                spans.append(time...time)
            }
        }
        trackedSpans = spans
        let interval = trackingInterval > 0 ? trackingInterval : 0.1
        // 공백은 두 줄 모두에서 잘라 낸다. 수동 박스 하나뿐인 점은 공백 밖에 있을 때만 남긴다.
        autoSpans = (value?.trackedSpans(maximumGap: Self.maximumObservationGap) ?? []).subtracting(blanks)
            .filter { $0.duration > 0.002 || blanks.isEmpty }.map { $0.start.seconds...$0.end.seconds }
        let manualCoverage = merged?.manualCoverage(with: manualBoxes, interval: interval, gaps: manualGaps) ?? []
        let points = manualCoverage.filter { span in span.duration <= 0 && !blanks.contains { $0.start <= span.start && span.start <= $0.end } }
        manualSpans = (manualCoverage.filter { $0.duration > 0 }.subtracting(blanks) + points)
            .sorted { $0.start < $1.start }.map { $0.start.seconds...$0.end.seconds }
        // 두 줄이 겹치는 곳이 수동 박스가 자동 추적을 대신하는 곳이다.
        overriddenSpans = autoSpans.flatMap { auto in
            manualSpans.compactMap { manual -> ClosedRange<Double>? in
                let low = max(auto.lowerBound, manual.lowerBound), high = min(auto.upperBound, manual.upperBound)
                return high > low ? low...high : nil
            }
        }
        rebuildCropPath()
    }

    // MARK: 리프레이밍

    /// 설정이 바뀌면 추적은 다시 하지 않고 크롭 경로만 다시 만든다.
    private func rebuildCropPath() {
        guard let trajectory, !trajectory.observations.isEmpty, let sourceSize else {
            cropPath = nil
            return
        }
        cropPath = DefaultCropPathGenerator(keyTimestamps: Set(manualBoxes.map(\.timestamp)))
            .makeCropPath(from: trajectory, sourceSize: sourceSize, configuration: reframing)
    }

    /// 이보다 넓게 떨어진 두 관측은 이어진 것으로 보지 않는다. 고를 수 있는 가장 긴 추적 간격보다 넉넉히 크다.
    private static let maximumObservationGap = 0.75

    /// 현재 시각의 추적 박스. 앞뒤 관측 사이를 시간으로 보간한다. 그 시각이 추적된 구간 밖이면 nil이다.
    var currentBox: PixelRect? {
        if analysisProgress != nil { return liveBox }
        guard let trajectory, !observationTimes.isEmpty, !isInBlank(currentTime) else { return nil }
        var low = 0, high = observationTimes.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if observationTimes[middle] <= currentTime + 0.001 { low = middle } else { high = middle - 1 }
        }
        let before = trajectory.observations[low]
        guard low + 1 < observationTimes.count, observationTimes[low] <= currentTime,
              observationTimes[low + 1] - observationTimes[low] <= Self.maximumObservationGap else {
            return abs(observationTimes[low] - currentTime) < 0.05 ? before.boundingBox : nil
        }
        let fraction = (currentTime - observationTimes[low]) / max(observationTimes[low + 1] - observationTimes[low], 0.0001)
        return before.boundingBox.interpolated(to: trajectory.observations[low + 1].boundingBox, t: min(max(fraction, 0), 1))
    }

    var currentCrop: PixelRect? {
        // 추적하는 동안에는 아직 크롭 경로가 없으므로, 보이는 프레임의 박스로 바로 계산한다.
        if analysisProgress != nil, let sourceSize {
            return liveBox.map { reframing.region(around: $0, sourceSize: sourceSize) }
        }
        // 구간의 첫 프레임이나 마지막 프레임에 서 있으면 시각이 구간의 경계보다 아주 조금 밖일 수 있다.
        // 그러면 앞 구간에서 멈춘 크롭이 나오므로, 구간 안의 시각으로 당겨서 찾는다.
        var time = currentTime
        if let span = trackedSpans.first(where: { $0.lowerBound - 0.05 <= time && time <= $0.upperBound + 0.05 }) {
            time = min(max(time, span.lowerBound + 0.0005), max(span.upperBound - 0.0005, span.lowerBound + 0.0005))
        }
        return cropPath?.region(at: VideoTimestamp(seconds: time, timescale: 60000))
    }

    /// 현재 시각이 추적된 구간 안인지. 추적하는 동안에는 보이는 프레임에 박스가 있는지로 본다.
    var isCurrentTimeTracked: Bool {
        if analysisProgress != nil { return liveBox != nil }
        if isInBlank(currentTime) { return false }
        return trackedSpans.contains { $0.lowerBound - 0.05 <= currentTime && currentTime <= $0.upperBound + 0.05 }
    }

    /// 그 시각이 공백 안인지. 공백의 양 끝 프레임은 공백에 든다.
    func isInBlank(_ seconds: Double) -> Bool {
        blankSpans.contains { $0.lowerBound - 0.0005 <= seconds && seconds <= $0.upperBound + 0.0005 }
    }

    /// 재생 중에 추적되지 않은 곳에 들어서면 다음 추적 구간으로 건너뛴다. 더 없으면 멈춘다.
    private func skipUntrackedWhilePlaying() {
        guard isPlaying, playsTrackedOnly, !trackedSpans.isEmpty, !isCurrentTimeTracked else { return }
        if let next = trackedSpans.first(where: { $0.lowerBound > currentTime }) {
            player.seek(to: CMTime(seconds: next.lowerBound, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            player.pause()
            isPlaying = false
        }
    }

    var isCurrentTimeInFailure: Bool {
        if analysisProgress != nil { return liveLost }
        return failures.contains { $0.span.start.seconds <= currentTime && currentTime < $0.span.end.seconds }
    }

    /// 화면 비율 템플릿. 비율과 출력 해상도를 함께 정한다.
    var preset: FramePreset = .shorts { didSet { reframing.aspectRatio = preset.aspectRatio(source: sourceSize) } }

    var outputSize: PixelSize { exportResolution.outputSize(for: reframing.aspectRatio) }

    /// 내보낼 범위. 추적된 구간만 내보내면 그 구간들, 아니면 nil(전체)이다.
    var exportRanges: [TimeSpan]? {
        guard exportsTrackedOnly, !trackedSpans.isEmpty else { return nil }
        return trackedSpans.filter { $0.upperBound > $0.lowerBound }.map {
            TimeSpan(start: VideoTimestamp(seconds: $0.lowerBound, timescale: 60000), end: VideoTimestamp(seconds: $0.upperBound, timescale: 60000))
        }
    }

    /// 내보낼 영상의 길이(초).
    var exportDuration: Double { exportRanges.map { $0.reduce(0) { $0 + $1.duration } } ?? duration }

    // MARK: 내보내기

    func export(to destination: URL) {
        guard let videoURL, let cropPath, exportProgress == nil else { return }
        let container: ExportConfiguration.Container = destination.pathExtension.lowercased() == "mov" ? .mov : .mp4
        // 저장 창에서 사용자가 덮어쓰기를 확인했으므로 덮어쓴다. 원본과 같은 경로는 내보내기가 거부한다.
        let frameRate = min(exportMaximumFrameRate ?? .infinity, metadata?.nominalFrameRate ?? 30)
        let bitRate = exportQuality.map { ExportConfiguration.bitRate(quality: $0, codec: exportCodec, outputSize: outputSize, frameRate: frameRate) }
        let configuration = ExportConfiguration(
            container: container, codec: exportCodec, outputSize: outputSize, bitRate: bitRate, overwrite: true,
            maximumFrameRate: exportMaximumFrameRate, ranges: exportRanges)
        exportProgress = 0
        status = "내보내는 중입니다."
        let exporter = ports.exporter
        exportTask = Task { [weak self] in
            // 창이 가려지거나 앱이 뒤에 있어도 일을 늦추지 않게 한다(App Nap). 끝나면 푼다.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "영상 내보내기")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                for try await event in exporter.export(source: videoURL, cropPath: cropPath, to: destination, configuration: configuration) {
                    if case .progress(let value) = event { self?.exportProgress = value }
                }
                // 취소하면 스트림이 오류 없이 끝난다. 그때는 파일이 없으므로 취소로 알린다.
                try Task.checkCancellation()
                self?.exportProgress = nil
                self?.status = "내보냈습니다: \(destination.path)"
            } catch is CancellationError {
                self?.exportProgress = nil
                self?.status = "내보내기를 취소했습니다."
            } catch {
                self?.exportProgress = nil
                self?.status = "내보내지 못했습니다: \(error.localizedDescription)"
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }
}
