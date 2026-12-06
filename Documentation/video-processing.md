# 영상 처리

디코딩, 미리보기 렌더링, 내보내기를 어떻게 할지 정리한다. API의 근거는 [api-survey.md](api-survey.md)에 있다.

## 파이프라인

분석, 크롭 경로 생성, 렌더링을 분리한다. 분석 결과는 캐시에 남고, 크롭 설정을 바꾸면 크롭 경로 생성부터 다시 한다.

```mermaid
flowchart TD
  IN[동영상 파일] --> META[메타데이터 추출]
  META --> DEC[프레임 디코딩]
  DEC --> DET[인물 검출]
  DET --> SEL[대상 선택]
  SEL --> TRK[인물 추적]
  TRK --> TRAJ[추적 경로]
  TRAJ --> CACHE[(분석 캐시)]
  CACHE --> SMOOTH[경로 안정화]
  CFG[리프레이밍 설정] --> SMOOTH
  SMOOTH --> CROP[크롭 경로]
  CROP --> PREV[미리보기 렌더링]
  CROP --> REND[내보내기 렌더링]
  REND --> ENC[인코딩]
  ENC --> OUT[새 동영상 파일]
```

## 디코딩

`AVAssetReader`와 `AVAssetReaderTrackOutput`으로 영상 트랙을 순서대로 읽는다. 프레임은 macOS 26의 `outputProvider(for:)`가 주는 `Provider.next()`로 받는다.

- 출력 픽셀 포맷은 `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange`(NV12)로 요청한다. Vision과 Core Image가 그대로 받는다.
- 프레임마다 샘플 버퍼의 Presentation Timestamp를 함께 넘긴다. 프레임 번호로 시간을 계산하지 않으므로 가변 프레임레이트 영상도 같은 방식으로 다룬다.
- 리더는 회전을 적용하지 않은 프레임을 준다. 트랙의 `preferredTransform`에서 방향을 구해 Vision에는 `orientation` 인자로, 렌더링에는 변환 행렬로 넘긴다.
- 프레임은 하나씩 받아 처리하고 넘긴다. 처리 단계가 밀리면 읽기를 멈추도록 `AsyncStream`의 버퍼 크기를 제한한다.
- 분석용 프레임은 긴 변 기준으로 줄여서 Vision에 넘길 수 있다. 줄이는 크기는 측정으로 정한다.

미리보기의 임의 탐색에는 `AVAssetReader`를 쓰지 않는다. 재생은 `AVPlayer`가 맡는다.

## 렌더링과 내보내기 방식 비교

| 방식 | 동적 크롭 | 프레임별 좌표 제어 | 인코딩 제어 | 미리보기와 공유 | 비고 |
|---|---|---|---|---|---|
| A. `AVAssetReader` + Core Image + `AVAssetWriter` | 된다 | 프레임마다 PTS와 크롭을 직접 다룬다 | 코덱, 비트레이트, 프로파일, 키프레임 간격을 직접 정한다 | 안 된다. 미리보기는 따로 만든다 | 코드가 가장 많다. 진행률과 취소를 직접 구현한다 |
| B. `AVVideoComposition` 커스텀 컴포지터 + `AVAssetExportSession` | 된다 | 컴포지션 시간으로 크롭 경로를 조회한다 | 프리셋 단위 | 된다. 같은 컴포지션을 `AVPlayerItem`에 붙인다 | 출력 타이밍이 `frameDuration`을 따른다. 인코딩 세부 설정을 못 한다 |
| C. `AVVideoComposition(applyingFiltersTo:)` + `AVAssetExportSession` | 된다 | B와 같다 | 프리셋 단위 | 된다 | B보다 코드가 적다. Core Image만 쓸 수 있다 |
| D. B의 컴포지션 + `AVAssetReaderVideoCompositionOutput` + `AVAssetWriter` | 된다 | B와 같다 | A와 같다 | 된다 | 렌더링 코드를 미리보기와 공유하면서 인코딩도 제어한다. 구성 요소가 가장 많다 |
| E. Metal 직접 렌더링 | 된다 | 직접 다룬다 | 인코딩은 A나 D와 조합한다 | 조합에 따라 다르다 | 셰이더와 텍스처 관리를 직접 한다. 크롭과 스케일만 하는 지금은 Core Image로 충분하다고 본다 |

크롭과 스케일은 Core Image로 한다. `CIImage.cropped(to:)`와 변환을 적용하고 `CIContext`로 출력 픽셀 버퍼에 그린다. `CIContext`는 Metal로 동작하므로 GPU 가속을 받는다. Metal을 직접 쓰는 방안은 Phase 5에서 측정한 뒤 판단한다.

### 1차 선택

| 용도 | 선택 | 이유 |
|---|---|---|
| Phase 1 내보내기 | A | 요구사항이 프레임별 좌표 변환과 인코딩 제어를 요구한다. 원본 PTS를 그대로 써서 가변 프레임레이트를 유지하고, 분석과 같은 디코딩 코드를 쓴다. UI가 없는 CLI라 미리보기와 공유할 필요가 없다 |
| Phase 2 미리보기 | C | `AVPlayer`가 재생과 탐색을 맡고, 프레임마다 크롭 경로에서 영역을 조회해 Core Image로 자른다. 재인코딩하지 않는다 |
| Phase 2 내보내기 | A를 유지 | Phase 1에서 검증한 코드를 그대로 쓴다 |

미리보기와 내보내기가 서로 다른 렌더링 경로를 타므로 결과가 어긋날 수 있다. 이를 막기 위해 "어느 시각에 어느 영역을 자를지"는 `CropPath` 하나에서만 조회하고, 잘라서 스케일하는 Core Image 코드도 한 함수로 공유한다. 그래도 어긋나면 D로 바꾼다.

## 오디오

오디오는 다시 인코딩하지 않고 그대로 복사한다.

- 오디오 트랙마다 `AVAssetReaderTrackOutput`을 출력 설정 `nil`로 만들어 압축된 샘플을 읽는다.
- `AVAssetWriterInput`도 출력 설정 `nil`로 만들고 원본의 포맷 정보를 넘긴다. `inputReceiver(for:)`가 주는 `SampleBufferReceiver`로 그대로 쓴다.
- 영상과 오디오의 시작 시각을 원본과 같게 둔다.

컨테이너를 바꿀 때(MOV에서 MP4로) 그대로 복사할 수 없는 오디오 코덱이 있을 수 있다. 그 경우에만 AAC로 다시 인코딩하고 이를 기록한다. Phase 1에서 테스트 영상으로 확인한다.

## 인코딩

| 항목 | Phase 1 | Phase 2 |
|---|---|---|
| 컨테이너 | MP4 | MP4, MOV |
| 코덱 | H.264 | H.264, HEVC |
| 해상도 | 크롭 영역의 종횡비를 유지하며 짝수 픽셀로 맞춘다. 기본 1080x1920 | 선택 |
| 프레임 타이밍 | 원본 PTS 그대로 | 원본 PTS 그대로. 프레임레이트 변경은 [requirements.md](requirements.md)의 Q-8 |
| 색 속성 | 원본의 color primaries, transfer function, YCbCr matrix를 출력 설정에 싣는다 | 같음 |

## 원본 보호

- 출력 경로가 원본과 같으면 거부한다.
- 임시 파일에 쓴 뒤 끝나면 최종 경로로 옮긴다. 취소하거나 실패하면 임시 파일을 지운다.
- 최종 경로에 이미 파일이 있으면 덮어쓰지 않고 오류를 낸다. CLI에서는 명시적인 옵션이 있을 때만 덮어쓴다.
