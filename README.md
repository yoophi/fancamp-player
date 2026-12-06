# AutoFanCam

여러 인물이 나오는 영상에서 한 명을 골라, 그 인물에 포커스를 맞춘 영상을 만드는 macOS 앱이다.

- macOS 26 이상, Swift 6, SwiftUI, Vision, Core ML, AVFoundation, Core Image
- 모든 처리는 로컬에서 한다. 원본 영상은 바꾸지 않는다
- 설계와 진행 상황은 [Documentation](Documentation/)에, 코드 구조 규칙은 [AGENTS.md](AGENTS.md)에 있다

## 빌드와 설치

```sh
swift build -c release          # 빌드
swift test                      # 테스트
Tools/check-architecture.sh     # 구조 규칙 검사
Tools/install-app.sh --run      # 릴리스로 빌드해 /Applications에 설치하고 실행
```

인물 검출 모델(`Models/yolo11s.mlpackage`)은 저장소에 넣지 않는다. `Tools/detector/convert.sh`로 만든다. MKV처럼 AVFoundation이 열지 못하는 영상을 가져오려면 `ffmpeg`가 있어야 한다.

## 버전

CalVer **`YYYY.M.PATCH`** 를 쓴다.

| 자리 | 뜻 | 예 |
| --- | --- | --- |
| `YYYY` | 릴리스한 해(네 자리) | `2026` |
| `M` | 릴리스한 달. 앞에 0을 붙이지 않는다 | `12`, `1` |
| `PATCH` | 그 달 안에서의 릴리스 순번. 0에서 시작해 릴리스마다 1씩 올리고, 달이 바뀌면 0으로 돌아간다 | `0`, `1` |

- 예: `2026.12.0` → `2026.12.1` → `2027.1.0`
- 지금 버전은 저장소 루트의 [`VERSION`](VERSION) 파일에 적는다. `Tools/install-app.sh`가 이 값을 앱의 `CFBundleShortVersionString`으로 넣는다
- 명령줄 도구 `fancam --version`도 같은 값을 쓴다(`Sources/fancam/FanCam.swift`)
- 빌드 번호(`CFBundleVersion`)는 빌드한 시각(`yyyyMMddHHmm`)이다
- 릴리스할 때는 `VERSION`을 올리고 같은 이름에 `v`를 붙인 태그를 단다(`v2026.12.0`)
