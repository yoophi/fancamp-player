# Apple API 조사

조사 기준일은 2026-12-06이다. 근거는 세 가지다.

- **SDK**: 이 Mac에 설치된 macOS SDK 26.5의 헤더와 Swift 인터페이스 파일(`Vision.swiftinterface`, `AVFoundation.swiftinterface`)
- **문서**: developer.apple.com 공식 문서. 아래 링크는 모두 응답을 확인했다
- **실측**: 이 Mac(Apple Silicon, macOS 26.6)에서 직접 조회한 값

아직 코드로 돌려 보지 않은 동작은 "POC에서 확인"으로 표시했다.

## 개발 환경

| 항목 | 값 |
|---|---|
| macOS | 26.6.2 (arm64) |
| Swift | 6.3.3 |
| 활성 개발 도구 | Command Line Tools (`/Library/Developer/CommandLineTools`) |
| Xcode | 27.2가 `/Applications/Xcode.app`에 있으나 `xcode-select`로 선택돼 있지 않다 |
| Swift Testing | Command Line Tools에 `Testing.framework`가 들어 있다 |

`xcodebuild`는 지금 상태로는 실행되지 않는다. Phase 1은 `swift build`와 `swift test`만 쓰므로 영향이 없다.

## Vision

Vision에는 API가 두 벌 있다. Objective-C 기반의 `VN*` 클래스와, macOS 15에서 추가된 Swift 전용 API다. 최소 지원 OS가 macOS 26이므로 Swift 전용 API를 쓴다.

### 인물 검출

| API | 지원 OS | 입력 | 출력 | 제약 |
|---|---|---|---|---|
| [`DetectHumanRectanglesRequest`](https://developer.apple.com/documentation/vision/detecthumanrectanglesrequest) | macOS 15 | `ImageRequestHandler`에 넘긴 이미지 (`CVPixelBuffer`, `CMSampleBuffer`, `CGImage`, `CIImage`) | `[HumanObservation]`: `boundingBox`(`NormalizedRect`), `confidence`, `isUpperBodyOnly`, `uuid` | `upperBodyOnly` 속성으로 상반신과 전신을 고른다. revision은 `revision2` 하나다 |
| [`VNDetectHumanRectanglesRequest`](https://developer.apple.com/documentation/vision/vndetecthumanrectanglesrequest) | macOS 10.15 (전신은 12.0) | `VNImageRequestHandler` | `[VNHumanObservation]` | `upperBodyOnly`의 기본값이 `YES`다. 전신 박스를 얻으려면 `NO`로 바꿔야 한다 |
| [`DetectHumanBodyPoseRequest`](https://developer.apple.com/documentation/vision/detecthumanbodyposerequest) | macOS 15 | 위와 같음 | `[HumanBodyPoseObservation]`: 관절 19개(코, 눈, 귀, 목, 어깨, 팔꿈치, 손목, root, 엉덩이, 무릎, 발목) | Bounding Box를 직접 주지 않는다. 관절 좌표에서 계산해야 한다 |
| [`GeneratePersonInstanceMaskRequest`](https://developer.apple.com/documentation/vision/generatepersoninstancemaskrequest) | macOS 15 (`VN` 버전은 14) | 위와 같음 | `InstanceMaskObservation`: 사람별 마스크, `instanceAtPoint(_:)` | 한 번에 구분하는 인원 수에 상한이 있는 것으로 알려져 있으나 SDK 헤더와 문서 요약에서 숫자를 확인하지 못했다. POC에서 확인 |

`HumanObservation`의 `uuid`는 관측마다 새로 만들어진다. 프레임 사이에서 같은 사람을 가리키는 ID가 아니다. 프레임 간 연결은 직접 해야 한다.

### 객체 추적

| API | 지원 OS | 입력 | 출력 | 제약 |
|---|---|---|---|---|
| [`TrackObjectRequest`](https://developer.apple.com/documentation/vision/trackobjectrequest) | macOS 15 | `init(detectedObject:_:frameAnalysisSpacing:)`. 시작 박스는 `BoundingBoxProviding & VisionObservation`인 관측 | `DetectedObjectObservation?`: 갱신된 `boundingBox`, `confidence` | `StatefulRequest`다. 같은 요청 인스턴스를 프레임마다 다시 실행해 상태를 이어 간다. 결과가 옵셔널이다 |
| [`VNTrackObjectRequest`](https://developer.apple.com/documentation/vision/vntrackobjectrequest) | macOS 10.13 | `inputObservation`에 직전 결과를 넣고 [`VNSequenceRequestHandler`](https://developer.apple.com/documentation/vision/vnsequencerequesthandler)로 프레임마다 실행 | `VNDetectedObjectObservation` | `trackingLevel`(fast, accurate)은 revision 2에서 효과가 없다고 헤더에 적혀 있다. `lastFrame`을 `YES`로 주면 추적기를 반납한다 |

추적기는 범용 객체 추적기다. 사람 전용이 아니며, 문서는 "같은 객체를 찾으려 시도한다"고만 설명한다. 가림 이후 복구나 사람 재식별에 대한 보장은 문서와 헤더 어디에도 없다.

**실측**: `supportedNumberOfTrackersAndReturnError:`로 조회한 동시 추적기 한도는 이 Mac에서 revision 1, 2와 fast, accurate 모든 조합에서 **32개**다. 기본 revision은 2다. 기기와 OS에 따라 다를 수 있으므로 실행 시점에 조회한다.

Swift `TrackObjectRequest`를 `ImageRequestHandler`로 프레임마다 실행할 때 상태가 어떻게 이어지는지는 인터페이스만으로 확정할 수 없다. POC에서 확인하고, 문제가 있으면 `VNTrackObjectRequest` + `VNSequenceRequestHandler`로 바꾼다.

### 외형 특징

| API | 지원 OS | 출력 | 비고 |
|---|---|---|---|
| [`GenerateImageFeaturePrintRequest`](https://developer.apple.com/documentation/vision/generateimagefeatureprintrequest) | macOS 15 (`VN` 버전은 10.15) | `FeaturePrintObservation`: 벡터 `data`, `distance(to:)` | `regionOfInterest`로 인물 박스 영역만 넣을 수 있다. 범용 이미지 임베딩이며 사람 재식별용으로 학습된 모델이 아니다. 재식별에 쓸 만한지는 Phase 3에서 측정한다 |

### 영상 단위 처리

| API | 지원 OS | 설명 | 판단 |
|---|---|---|---|
| [`VideoProcessor`](https://developer.apple.com/documentation/vision/videoprocessor) | macOS 15 | URL을 받아 요청을 일정 주기(`Cadence`)로 실행하고 결과를 `AsyncSequence`로 준다 | 디코딩을 Vision에 맡기므로 같은 프레임을 내보내기와 미리보기에 다시 쓸 수 없고, 프레임별 PTS와 회전 처리를 직접 제어하기 어렵다. 쓰지 않고 `AVAssetReader`로 직접 디코딩한다 |
| [`ImageRequestHandler`](https://developer.apple.com/documentation/vision/imagerequesthandler) | macOS 15 | 이미지 한 장에 요청을 실행한다. `perform`이 `async throws`다. `orientation` 인자로 회전을 알려 줄 수 있다 | 프레임마다 만든다 |

### 좌표

Vision의 정규화 좌표는 0~1 범위이고 원점이 **왼쪽 아래**다. Swift API의 `NormalizedRect`는 `toImageCoordinates(_:origin:)`로 픽셀 좌표로 바꿀 수 있고 `origin`에 `.upperLeft`를 줄 수 있다. 변환 규칙은 [coordinate-systems.md](coordinate-systems.md)에 정리했다.

### 연산 장치

Swift 요청마다 `setComputeDevice(_:for:)`가 있어 `MLComputeDevice`(CPU, GPU, Neural Engine)를 단계별로 지정할 수 있다. Core ML 모델을 직접 쓸 때는 [`MLComputeUnits`](https://developer.apple.com/documentation/coreml/mlcomputeunits)로 지정한다.

## AVFoundation

| API | 지원 OS | 용도 | 제약 |
|---|---|---|---|
| [`AVAssetReader`](https://developer.apple.com/documentation/avfoundation/avassetreader) + [`AVAssetReaderTrackOutput`](https://developer.apple.com/documentation/avfoundation/avassetreadertrackoutput) | macOS 10.7 | 트랙의 샘플을 순서대로 디코딩한다. 출력 설정을 `nil`로 주면 압축된 샘플을 그대로 준다(오디오 복사에 쓴다) | 프레임에 회전을 적용하지 않고 저장된 방향 그대로 준다. 회전은 트랙의 `preferredTransform`으로 직접 처리한다. 순차 읽기 전용이며 임의 탐색에는 맞지 않는다 |
| [`AVAssetWriter`](https://developer.apple.com/documentation/avfoundation/avassetwriter) + `AVAssetWriterInputPixelBufferAdaptor` | macOS 10.7 | 프레임마다 PTS를 지정해 인코딩한다. 코덱, 비트레이트, 프로파일을 직접 정한다 | 입력이 준비됐는지(`isReadyForMoreMediaData`) 확인하며 넣어야 한다 |
| [`AVVideoComposition`](https://developer.apple.com/documentation/avfoundation/avvideocomposition) + [`AVVideoCompositing`](https://developer.apple.com/documentation/avfoundation/avvideocompositing) | macOS 10.9 (커스텀 컴포지터) | 재생과 내보내기 양쪽에서 프레임을 가공한다. `AVPlayerItem`에 붙이면 재인코딩 없이 미리 볼 수 있다 | `frameDuration`으로 출력 타이밍이 정해진다. `sourceTrackIDForFrameTiming`을 지정하면 원본 트랙의 타이밍을 따른다 |
| `AVVideoComposition(applyingFiltersTo:applier:)` | macOS 15 (Swift) | Core Image 필터를 프레임마다 적용하는 컴포지션을 만든다. `applier`가 `async`다 | 블록 기반 `videoCompositionWithAsset:applyingCIFiltersWithHandler:`는 폐기 예정이다 |
| [`AVAssetExportSession`](https://developer.apple.com/documentation/avfoundation/avassetexportsession) | macOS 10.7 | 프리셋으로 내보낸다. `videoComposition`을 붙일 수 있다. `export(to:as:)`와 `states(updateInterval:)`는 macOS 15 | 인코딩 설정이 프리셋 단위다. 비트레이트나 프로파일을 직접 정할 수 없다 |

### macOS 26의 새 API를 쓴다

최소 지원 OS가 macOS 26으로 정해졌다([requirements.md](requirements.md)의 Q-1). SDK 26.5에서 폐기됐거나 폐기 예정인 API는 쓰지 않고 오른쪽 API를 쓴다.

| 쓰지 않는 API | 상태 | 대신 쓰는 API (macOS 26) |
|---|---|---|
| `AVMutableVideoComposition`, `AVMutableVideoCompositionInstruction`, `AVMutableVideoCompositionLayerInstruction` | macOS 26.0에서 폐기 | `AVVideoComposition.Configuration` 등 `Configuration` 구조체 |
| `AVAssetReaderOutput.copyNextSampleBuffer()` | 폐기 예정 | `AVAssetReader.outputProvider(for:)`가 주는 `Provider`의 `next()` (async) |
| `AVAssetWriterInput`에 직접 append | 폐기 예정 | `AVAssetWriter.inputReceiver(for:)`가 주는 `SampleBufferReceiver`의 `append(_:)` (async). 픽셀 버퍼용으로 `PixelBufferReceiver`가 있다 |
| `AVAssetReaderOutput.supportsRandomAccess` | 폐기 예정 | `outputProviderWithRandomAccess(for:)` |
| `AVAssetExportSession.exportAsynchronously` | macOS 15.0에서 폐기 | `export(to:as:)`, `states(updateInterval:)` |

"폐기 예정"은 헤더에 `API_TO_BE_DEPRECATED`로 표시된 것이다.

새 리더와 라이터 API는 `CMSampleBuffer` 대신 `CMReadySampleBuffer<CMSampleBuffer.DynamicContent>`를 주고받는다. 이 타입에서 픽셀 버퍼와 PTS를 꺼내는 방법, `PixelBufferReceiver`의 정확한 사용법은 인터페이스 선언만 확인했고 돌려 보지 않았다. POC의 P1-2와 P1-6에서 확인한다.

## Core ML

Phase 1과 Phase 2는 Core ML 모델을 직접 쓰지 않는다. Vision의 내장 요청만 쓴다. 외부 모델이 필요한지는 Phase 1 측정 결과로 판단하며, 후보와 라이선스는 [tracking-strategy.md](tracking-strategy.md)에 있다.
