# 좌표계

이 프로젝트에는 좌표계가 네 개 나온다. 변환을 한 곳에 모으고 단위 테스트로 검증한다.

## 네 좌표계

| 좌표계 | 단위 | 원점 | Y축 | 쓰는 곳 |
|---|---|---|---|---|
| Source | 픽셀 | 왼쪽 위 | 아래 | Domain 전체. 추적 경로, 크롭 영역, 캐시 |
| Vision | 0~1 정규화 | 왼쪽 아래 | 위 | Vision 요청의 입력과 결과 |
| View | 포인트 | 왼쪽 위 | 아래 | SwiftUI 오버레이, 클릭 위치 |
| Output | 픽셀 | 왼쪽 위 | 아래 | 내보낸 영상 |

**Source가 기준 좌표계다.** Source는 회전 메타데이터를 적용한 뒤, 곧 사용자가 보는 방향의 영상이다. 1920x1080으로 저장됐지만 90도 회전 표시가 붙은 세로 영상의 Source 크기는 1080x1920이다.

Domain의 타입은 Source 좌표만 담는다. Vision 좌표와 View 좌표는 경계에서 바로 변환하며 Domain 안으로 들이지 않는다.

```mermaid
flowchart LR
  V[Vision 정규화] -- "검출 결과를 받을 때" --> S[Source 픽셀]
  S -- "추적 시작 박스를 넘길 때" --> V
  S -- "오버레이를 그릴 때" --> W[View 포인트]
  W -- "클릭을 받을 때" --> S
  S -- "크롭 영역으로 렌더링할 때" --> O[Output 픽셀]
```

## 저장된 방향과 표시 방향

`AVAssetReader`는 저장된 방향 그대로 프레임을 준다. 트랙의 `preferredTransform`이 표시 방향으로 가는 변환이다.

- 메타데이터를 추출할 때 `naturalSize`에 `preferredTransform`을 적용해 Source 크기를 구한다.
- Vision에는 저장된 방향의 픽셀 버퍼와 함께 `orientation`을 넘긴다. Vision이 표시 방향 기준의 정규화 좌표로 결과를 준다.
- 렌더링할 때는 `CIImage`에 방향을 먼저 적용해 Source 방향으로 만든 뒤 크롭한다.

`preferredTransform`에서 `CGImagePropertyOrientation`을 구하는 대응은 0도, 90도, 180도, 270도 네 경우를 표로 구현하고 네 경우를 모두 테스트한다. 좌우 반전이 섞인 변환은 지원하지 않고 오류로 알린다.

## 변환 규칙

Source 크기를 `(W, H)`라고 한다.

### Vision과 Source

Vision 사각형 `(x, y, w, h)`를 Source 사각형으로 바꾼다. Y축을 뒤집을 때 사각형의 높이를 빼야 한다.

```text
sx = x * W
sy = (1 - y - h) * H
sw = w * W
sh = h * H
```

반대 방향은 다음과 같다.

```text
x = sx / W
y = 1 - (sy + sh) / H
w = sw / W
h = sh / H
```

Swift API에서는 `NormalizedRect.toImageCoordinates(_:origin: .upperLeft)`가 같은 계산을 한다. 직접 구현한 식과 결과가 같은지 테스트로 확인한 뒤 하나만 쓴다.

분석용 프레임을 줄여서 Vision에 넘겨도 정규화 좌표는 달라지지 않는다. 항상 원본의 `(W, H)`를 곱한다.

### Source와 View

영상은 뷰 안에 Aspect Fit으로 그려진다. 뷰 크기를 `(vw, vh)`라고 한다.

```text
scale   = min(vw / W, vh / H)
offsetX = (vw - W * scale) / 2
offsetY = (vh - H * scale) / 2

viewX = offsetX + sx * scale
viewY = offsetY + sy * scale
```

반대 방향은 다음과 같다.

```text
sx = (viewX - offsetX) / scale
sy = (viewY - offsetY) / scale
```

`offsetX`나 `offsetY`가 0보다 크면 레터박스가 있다는 뜻이다. 클릭이 레터박스 영역에 떨어지면 Source 범위를 벗어나므로 무시한다.

### Source와 Output

크롭 영역 `(cx, cy, cw, ch)`를 출력 크기 `(ow, oh)`로 스케일한다. 크롭 영역의 종횡비는 출력의 종횡비와 같다.

```text
outX = (sx - cx) * ow / cw
outY = (sy - cy) * oh / ch
```

Core Image의 좌표는 원점이 왼쪽 아래다. Core Image로 크롭할 때는 Y를 `H - cy - ch`로 뒤집는다. 이 변환은 렌더링 함수 한 곳에만 둔다.

## 흔한 실수

| 실수 | 증상 | 막는 방법 |
|---|---|---|
| Y축을 뒤집으면서 높이를 빼지 않는다 | 박스가 자기 높이만큼 위나 아래로 어긋난다 | 변환 왕복 테스트 |
| 저장된 크기를 Source 크기로 쓴다 | 세로 영상에서 박스가 찌그러진다 | 회전 영상 테스트. 타입에서 저장 크기와 표시 크기를 구분한다 |
| 레터박스 오프셋을 빼먹는다 | 창 크기에 따라 오버레이가 어긋난다 | 여러 뷰 크기로 변환 테스트 |
| 줄인 프레임의 크기를 곱한다 | 박스가 작게 나온다 | 정규화 좌표에는 항상 원본 크기를 곱한다 |
| Core Image의 원점을 왼쪽 위로 착각한다 | 크롭이 위아래로 뒤집힌 위치를 자른다 | 렌더링 테스트에서 알려진 위치의 픽셀 색을 확인한다 |
| 크롭 크기가 홀수다 | 인코더가 거부하거나 한 픽셀 줄이 생긴다 | 출력 크기를 짝수로 맞춘다 |

## 타입

좌표계를 타입으로 구분한다. `CGRect` 하나를 돌려 쓰지 않는다.

| 타입 | 좌표계 | 모듈 |
|---|---|---|
| `PixelRect`, `PixelPoint`, `PixelSize` | Source 또는 Output | `FanCamCore` |
| `NormalizedRect` (Vision 제공) | Vision | `FanCamMedia` 안에서만 |
| `CGRect`, `CGPoint` | View | 앱 타깃 안에서만 |

변환 함수는 `FanCamCore`의 `CoordinateConverter`에 모은다. Vision 타입이 필요한 변환만 `FanCamMedia`에 둔다.
