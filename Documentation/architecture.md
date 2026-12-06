# 아키텍처

모듈 구성, 데이터 모델, 핵심 인터페이스를 정리한다. 이 문서의 Swift 선언은 설계안이다. Swift 6 모드에서 타입 검사가 통과하는 것까지 확인했고 구현은 아직 없다.

## 헥사고날 구조 (2026-12-06)

코드는 헥사고날 아키텍처(포트와 어댑터)를 따른다. 지킬 규칙은 저장소의 [AGENTS.md](../AGENTS.md)에 있고, `Tools/check-architecture.sh`가 import를 보고 점검한다. 아래 "모듈"의 구성은 그대로이고, 이 절은 그 뒤에 더한 것을 적는다.

```mermaid
flowchart LR
  subgraph Driving[구동 어댑터]
    VIEW[ContentView 등 화면] --> MODEL[AppModel]
    CLI[fancam 명령]
  end
  subgraph Core[FanCamCore]
    PORTS[Ports]
    DOMAIN[Domain]
    RULES[Application, Tracking, Reframing]
  end
  subgraph Driven[FanCamMedia의 어댑터]
    A1[FileProjectStore]
    A2[FileAnalysisCache]
    A3[FileWorkFolderStore]
    A4[FFmpegVideoImporting]
    A5[AVVideoInspector]
    A6[SeedTrackingService]
    A7[AssetWriterExporter]
  end
  MODEL --> PORTS
  MODEL --> RULES
  CLI --> PORTS
  A1 & A2 & A3 & A4 & A5 & A6 & A7 -->|구현| PORTS
  COMP[Composition.swift<br/>AppDependencies.live] -.끼운다.-> MODEL
  COMP -.만든다.-> Driven
```

앱이 쓰는 포트(`Sources/FanCamCore/Ports/ApplicationPorts.swift`)와 구현은 다음과 같다.

| 포트 | 하는 일 | 구현(`FanCamMedia`) |
|---|---|---|
| `ProjectStore` | 팬캠 문서를 읽고 쓰고, 문서의 영상을 찾는다 | `FileProjectStore`(JSON 파일) |
| `AnalysisDocumentStore` | 문서 없이 연 영상의 분석 결과를 지문으로 저장한다 | `FileAnalysisCache` |
| `VideoFingerprinting` | 영상 파일의 지문을 만든다 | `FileAnalysisCache` |
| `VideoInspecting` | 영상의 메타데이터를 읽는다 | `AVVideoInspector` |
| `VideoImporting` | MKV·WebM을 MP4로 바꿔 가져온다 | `FFmpegVideoImporting`(`VideoImporter`) |
| `WorkFolderStore` | 작업 폴더에 영상을 복사하고 문서 이름을 정하고 바꾼다 | `FileWorkFolderStore`(`WorkFolder`) |
| `PersonTrackingService` | 한 프레임에서 인물을 찾고, 지정한 한 명을 앞뒤로 추적한다 | `SeedTrackingService`(`SeedTracking`) |
| `VideoExporter` | 크롭 경로를 적용해 새 파일로 쓴다 | `AssetWriterExporter` |

- 팬캠 문서의 모델(`FanCamProject`, `AnalysisDocument`)은 코어의 도메인이다. 파일로 읽고 쓰는 일만 어댑터가 한다.
- 이름을 짓는 규칙(임시 문서 이름, 번호 붙이기)은 코어의 `WorkFolderNaming`이고, 그 이름의 파일이 있는지 보는 일은 어댑터가 한다.
- `AppModel`은 `AppDependencies`(포트 묶음)만 받는다. 어댑터를 만들어 끼우는 곳은 `Sources/FanCamApp/Composition.swift` 하나다.
- `AVPlayer`는 앱의 화면 기술이라 `AppModel`이 직접 쓴다. 플레이어의 시각(`CMTime`)과 코어의 시각을 바꾸는 일도 앱이 한다.
- CLI(`fancam`)는 명령마다 어댑터를 직접 만들어 쓴다. 명령 파일 하나가 그 명령의 조립 지점이다.

결정: 모듈을 더 쪼개지 않았다. 코어, 어댑터, 구동 어댑터의 경계가 이미 SwiftPM 타깃의 경계와 같고, 코어가 어댑터를 import할 수 없다는 것은 `Package.swift`의 의존 선언이 보장한다. 앱 안에서 어댑터의 이름을 쓰는 파일을 제한하는 것만 스크립트로 점검한다.

## 모듈

SwiftPM 패키지 하나에 모듈 세 개로 시작한다. 요구사항의 폴더 구조(Features, Core 아래 기능별 폴더)는 모듈 안의 폴더로 반영하고, 모듈 경계는 의존 방향을 강제하는 데 필요한 만큼만 둔다.

```mermaid
flowchart TD
  APP[AutoFanCamApp<br/>SwiftUI 앱, Phase 2] --> MEDIA
  CLI[fancam<br/>CLI, Phase 1] --> MEDIA
  APP --> CORE
  CLI --> CORE
  MEDIA[FanCamMedia<br/>AVFoundation, Vision, Core Image] --> CORE
  CORE[FanCamCore<br/>순수 Swift]
```

| 모듈 | 내용 | 의존하는 것 |
|---|---|---|
| `FanCamCore` | 데이터 모델, 좌표 변환, 포트(프로토콜), 크롭 경로 생성, 안정화, 검출 연관 로직, 실패 정책 | Foundation만 |
| `FanCamMedia` | 포트의 구현. 디코딩, Vision 검출과 추적, Core Image 렌더링, 내보내기, JSON 캐시 | `FanCamCore`, AVFoundation, Vision, Core Image |
| `fancam` | Phase 1의 CLI. 인자를 받아 위 둘을 조립한다 | 위 둘, swift-argument-parser |
| `AutoFanCamApp` | Phase 2의 SwiftUI 앱. 화면, 뷰 모델, 미리보기 | 위 둘, SwiftUI, AVKit |

`FanCamCore`는 Vision도 AVFoundation도 import하지 않는다. 그래서 크롭 경로와 안정화, 연관 로직을 영상 파일 없이 합성 데이터로 테스트할 수 있다. Vision을 Core ML 모델로 바꿔도 `FanCamMedia` 안의 구현 하나만 바뀐다.

### 폴더

```text
Package.swift
Sources/
  FanCamCore/
    Domain/          데이터 모델, 좌표 변환
    Ports/           프로토콜
    Tracking/        IoU 연관, 실패 판정
    Reframing/       크롭 경로 생성, 안정화
  FanCamMedia/
    Video/           디코딩, 메타데이터
    Detection/       Vision 검출
    Tracking/        Vision 추적
    Rendering/       Core Image 크롭
    Export/          AVAssetWriter 내보내기
    Persistence/     JSON 캐시
  fancam/            CLI
Tests/
  FanCamCoreTests/
  FanCamMediaTests/
Documentation/
```

모듈을 더 나누는 기준은 두 가지다. 한 모듈의 빌드 시간이 부담이 될 때, 또는 Core ML 모델처럼 무거운 리소스를 선택적으로 넣어야 할 때다.

## 데이터 모델

모두 `FanCamCore`에 있고 `Codable`, `Sendable`이다. 좌표는 전부 Source 좌표계다([coordinate-systems.md](coordinate-systems.md)).

### 좌표와 시간

```swift
public struct PixelSize: Codable, Sendable, Hashable { public var width: Double; public var height: Double }
public struct PixelPoint: Codable, Sendable, Hashable { public var x: Double; public var y: Double }
public struct PixelRect: Codable, Sendable, Hashable {
    public var x: Double; public var y: Double; public var width: Double; public var height: Double
}

public struct VideoTimestamp: Codable, Sendable, Hashable, Comparable {
    public var value: Int64
    public var timescale: Int32
}
public struct TimeSpan: Codable, Sendable, Hashable { public var start: VideoTimestamp; public var end: VideoTimestamp }
```

`VideoTimestamp`는 `CMTime`의 값과 timescale을 그대로 옮긴 것이다. 원본의 Presentation Timestamp를 손실 없이 보존한다.

### 영상

```swift
public enum VideoRotation: Int, Codable, Sendable { case none = 0, cw90 = 90, cw180 = 180, cw270 = 270 }

public struct VideoMetadata: Codable, Sendable {
    public var storedSize: PixelSize        // 파일에 저장된 크기
    public var displaySize: PixelSize       // 회전을 적용한 크기 = Source 좌표계의 크기
    public var rotation: VideoRotation
    public var duration: VideoTimestamp
    public var nominalFrameRate: Double
    public var isVariableFrameRate: Bool
    public var videoCodec: String
    public var audioTrackCount: Int
    public var colorPrimaries: String?
    public var transferFunction: String?
    public var yCbCrMatrix: String?
}

public struct AssetFingerprint: Codable, Sendable, Hashable {
    public var fileSize: Int64
    public var modificationDate: Date
    public var contentHash: String          // 파일 앞뒤 일부의 해시
}

public struct VideoAsset: Codable, Sendable {
    public var url: URL
    public var fingerprint: AssetFingerprint
    public var metadata: VideoMetadata
}
```

`AssetFingerprint`는 캐시가 같은 원본을 가리키는지 판단하는 데 쓴다. 파일 전체를 해시하지 않고 크기, 수정 시각, 앞뒤 일부의 해시를 함께 본다. 큰 파일을 매번 다 읽지 않기 위해서다.

### 검출과 추적

```swift
public struct PersonDetection: Codable, Sendable, Identifiable {
    public var id: UUID
    public var timestamp: VideoTimestamp
    public var boundingBox: PixelRect
    public var confidence: Double
}

public struct TrackingObservation: Codable, Sendable {
    public var timestamp: VideoTimestamp
    public var boundingBox: PixelRect
    public var confidence: Double
}

public struct TrackingTarget: Codable, Sendable {
    public var trackID: Int
    public var selectedAt: VideoTimestamp
    public var initialBox: PixelRect
}

public struct TrackingFailure: Codable, Sendable {
    public enum Reason: String, Codable, Sendable { case lost, drifted, ambiguous, outOfFrame }
    public var span: TimeSpan
    public var reason: Reason
}

public struct TrackingTrajectory: Codable, Sendable {
    public var target: TrackingTarget
    public var observations: [TrackingObservation]   // 시간순
    public var failures: [TrackingFailure]
}
```

포즈 정보는 Phase 4에서 `TrackingObservation`에 옵셔널 필드로 더한다.

### 리프레이밍

```swift
public struct AspectRatio: Codable, Sendable, Hashable { public var width: Int; public var height: Int }
public enum FailurePolicy: String, Codable, Sendable { case holdLast, interpolate, predict, zoomOut }

public struct ReframingConfiguration: Codable, Sendable, Hashable {
    public var aspectRatio: AspectRatio
    public var zoom: Double
    public var smoothingTimeConstant: Double
    public var verticalAnchor: Double
    public var failurePolicy: FailurePolicy
}

public struct CropKeyframe: Codable, Sendable {
    public var timestamp: VideoTimestamp
    public var region: PixelRect            // 항상 원본 경계 안
}

public struct CropPath: Codable, Sendable {
    public var sourceSize: PixelSize
    public var keyframes: [CropKeyframe]    // 시간순
    public func region(at time: VideoTimestamp) -> PixelRect   // 키프레임 사이는 선형 보간
}
```

`CropPath.region(at:)`이 미리보기와 내보내기가 함께 쓰는 유일한 조회 지점이다. `CropRegion`이라는 별도 타입은 두지 않고 `PixelRect`를 쓴다.

### 분석 결과

```swift
public struct EngineVersion: Codable, Sendable, Hashable {
    public var detector: String
    public var tracker: String
    public var schema: Int
}

public struct AnalysisSettings: Codable, Sendable, Hashable {
    public var detectionInterval: Int
    public var trackingInterval: Int
    public var analysisMaxDimension: Int?
}

public struct AnalysisResult: Codable, Sendable {
    public var fingerprint: AssetFingerprint
    public var engine: EngineVersion
    public var settings: AnalysisSettings
    public var detections: [PersonDetection]
    public var trajectories: [TrackingTrajectory]
}
```

`AnalysisResult`에는 크롭 경로가 없다. 크롭 경로는 설정이 바뀔 때마다 다시 계산하는 값이다.

## 포트

`FanCamCore`에 정의하고 `FanCamMedia`가 구현한다. 프레임의 픽셀 데이터 타입(`CVPixelBuffer`)을 Core에 들이지 않으려고 연관 타입 `Frame`을 쓴다.

```swift
public protocol VideoFrame: Sendable {
    var timestamp: VideoTimestamp { get }
}

public protocol VideoFrameProvider: Sendable {
    associatedtype Frame: VideoFrame
    func metadata() async throws -> VideoMetadata
    /// 프레임을 시간순으로 하나씩 준다. 소비자가 느리면 읽기를 멈춘다.
    func frames(in span: TimeSpan?) -> AsyncThrowingStream<Frame, Error>
}

public protocol PersonDetector: Sendable {
    associatedtype Frame: VideoFrame
    var version: String { get }
    func detect(in frame: Frame) async throws -> [PersonDetection]
}

public protocol PersonTracker: Sendable {
    associatedtype Frame: VideoFrame
    var version: String { get }
    func start(target: TrackingTarget, in frame: Frame) async throws
    func track(in frame: Frame) async throws -> TrackingStep
    func finish() async
}

public enum TrackingStep: Sendable {
    case tracked(TrackingObservation)
    case failed(TrackingFailure.Reason)
}

public protocol PersonReIdentifier: Sendable {
    associatedtype Frame: VideoFrame
    associatedtype Descriptor: Sendable
    func describe(_ box: PixelRect, in frame: Frame) async throws -> Descriptor
    /// 0에서 1 사이. 클수록 같은 사람일 가능성이 높다.
    func similarity(_ a: Descriptor, _ b: Descriptor) -> Double
}

public protocol TrajectorySmoother: Sendable {
    func smooth(_ points: [TimedPoint], configuration: ReframingConfiguration) -> [TimedPoint]
}

public protocol CropPathGenerator: Sendable {
    func makeCropPath(from trajectory: TrackingTrajectory, sourceSize: PixelSize,
                      configuration: ReframingConfiguration) -> CropPath
}

public protocol VideoExporter: Sendable {
    /// 취소는 스트림을 소비하는 Task를 취소해서 한다. 취소하면 임시 파일을 지운다.
    func export(asset: VideoAsset, cropPath: CropPath, to destination: URL,
                configuration: ExportConfiguration) -> AsyncThrowingStream<ExportProgress, Error>
}

public protocol AnalysisCache: Sendable {
    /// 지문이나 엔진 버전이 다르면 nil을 준다.
    func load(for asset: VideoAsset, engine: EngineVersion) async throws -> AnalysisResult?
    func save(_ result: AnalysisResult) async throws
}
```

### 책임

| 컴포넌트 | 책임 | 하지 않는 일 | 첫 구현 | 단계 |
|---|---|---|---|---|
| `VideoFrameProvider` | 메타데이터 추출, 프레임을 PTS와 함께 순서대로 공급, 역압 처리 | 임의 탐색, 재생 | `AssetReaderFrameProvider` | P1 |
| `PersonDetector` | 프레임 하나에서 인물 박스를 찾아 Source 좌표로 준다 | 프레임 간 연결 | `VisionPersonDetector` | P1 |
| `PersonTracker` | 대상 한 명의 위치를 프레임마다 갱신하고, 못 찾으면 사유를 준다 | 다른 인물로 전환, 크롭 계산 | `VisionObjectTracker` | P1 |
| `PersonReIdentifier` | 박스 영역의 외형을 요약하고 두 요약의 유사도를 준다 | 추적 | 없음 | P3 |
| `TrajectorySmoother` | 시간별 점의 흔들림을 줄인다 | 경계 처리 | `EMASmoother` | P1 |
| `CropPathGenerator` | 추적 경로와 설정으로 크롭 경로를 만든다. 실패 정책과 경계 처리를 포함한다 | 프레임 읽기 | `DefaultCropPathGenerator` | P1 |
| `VideoExporter` | 크롭 경로를 적용해 새 파일로 쓴다. 오디오 복사, 진행률, 취소, 임시 파일 정리 | 원본 수정 | `AssetWriterExporter` | P1 |
| `AnalysisCache` | 분석 결과를 저장하고 읽는다. 원본 지문과 엔진 버전으로 무효화한다 | 크롭 경로 저장 | `JSONAnalysisCache` | P2 |
| `VideoPreviewRenderer` | 재생 중 프레임마다 크롭 경로를 조회해 잘라 보여 준다 | 인코딩 | `AVVideoComposition` 기반 | P2 |

`VideoPreviewRenderer`는 `AVPlayer`와 SwiftUI에 묶이므로 앱 타깃에 두고 Core의 포트로 만들지 않는다. 인터페이스는 Phase 2를 시작할 때 정한다.

`TrackingTrajectory`와 `CropPath`는 프로토콜이 아니라 데이터 타입이다. 구현이 하나뿐이므로 추상화하지 않는다.

## 분석 흐름

검출, 추적, 실패 판정을 조립하는 곳은 `FanCamCore`의 `TrackingAnalyzer`다. 포트만 알고 구현을 모른다.

```mermaid
sequenceDiagram
  participant A as TrackingAnalyzer
  participant P as VideoFrameProvider
  participant D as PersonDetector
  participant T as PersonTracker
  A->>P: frames(in:)
  loop 프레임마다
    P-->>A: Frame
    A->>T: track(in:)
    T-->>A: tracked 또는 failed
    opt 검출 주기일 때
      A->>D: detect(in:)
      D-->>A: [PersonDetection]
      A->>A: 추적 박스와 검출을 대조해 drifted 판정
    end
    A->>A: 관측 또는 실패 구간을 경로에 추가
  end
  A-->>A: TrackingTrajectory
```

## 동시성

| 대상 | 격리 | 이유 |
|---|---|---|
| 데이터 모델 | 값 타입, `Sendable` | 어디로든 넘길 수 있다 |
| 추적기 | `actor` | 프레임 사이에 상태를 가진다 |
| 분석과 내보내기 | MainActor 밖의 `Task` | UI를 막지 않는다 |
| 뷰 모델 (Phase 2) | `@MainActor` | UI 상태를 바꾼다 |
| 진행률 | `AsyncThrowingStream` | 소비하는 쪽이 MainActor에서 받는다 |
| 취소 | `Task` 취소 | 프레임 루프마다 `Task.checkCancellation()`을 부른다 |

프레임 스트림은 버퍼 크기를 제한해, 처리 단계가 밀리면 디코딩이 멈추게 한다. `CVPixelBuffer`는 복사하지 않고 참조로 넘긴다. 프레임 타입의 `Sendable` 준수 방법(`@unchecked Sendable`로 감쌀지 여부)은 구현하면서 정하고 [technical-decisions.md](technical-decisions.md)에 기록한다.

## 측정

`FanCamCore`에 `Metrics` 수집기를 두고 단계마다 걸린 시간을 기록한다. CLI는 끝날 때 요약을 출력한다. 측정 항목은 [performance-benchmark.md](performance-benchmark.md)에 있다.
