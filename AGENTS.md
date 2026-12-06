# AutoFanCam 작업 규칙

여러 인물 중 한 명을 골라 그 한 명이 포커스된 영상을 만드는 macOS 앱이다. 이 문서는 이 저장소에서 코드를 고치는 사람과 에이전트가 지킬 규칙이다.

## 아키텍처

코드 구조는 헥사고날 아키텍처(포트와 어댑터)를 따른다. 의존은 항상 바깥에서 안쪽으로만 향한다.

```mermaid
flowchart LR
  subgraph Driving[구동 어댑터]
    APP[FanCamApp<br/>SwiftUI 앱]
    CLI[fancam<br/>CLI]
  end
  subgraph Core[FanCamCore]
    DOMAIN[Domain<br/>모델과 규칙]
    APPL[Application, Tracking, Reframing<br/>순수한 계산]
    PORTS[Ports<br/>프로토콜]
  end
  subgraph Driven[피구동 어댑터]
    MEDIA[FanCamMedia<br/>AVFoundation, Vision, Core ML,<br/>파일, ffmpeg]
  end
  APP --> PORTS
  APP --> DOMAIN
  CLI --> PORTS
  CLI --> DOMAIN
  MEDIA -->|구현| PORTS
  MEDIA --> DOMAIN
  APP -.조립 지점에서만.-> MEDIA
  CLI -.조립.-> MEDIA
```

| 계층 | 위치 | 담는 것 | 의존해도 되는 것 |
|---|---|---|---|
| 도메인 | `Sources/FanCamCore/Domain` | 값과 모델(좌표, 시각, 추적 경로, 크롭 경로, 팬캠 문서) | Foundation |
| 응용 규칙 | `Sources/FanCamCore/Application`, `Tracking`, `Reframing` | 파일이나 영상 없이 계산할 수 있는 규칙(연관, 실패 판정, 크롭 경로, 이름 짓기) | 도메인 |
| 포트 | `Sources/FanCamCore/Ports` | 바깥 세계를 쓰는 프로토콜(영상 읽기, 검출, 추적, 내보내기, 문서 저장, 작업 폴더, 가져오기) | 도메인 |
| 피구동 어댑터 | `Sources/FanCamMedia` | 포트의 구현. AVFoundation, Vision, Core ML, Core Image, 파일 시스템, ffmpeg | 코어 |
| 구동 어댑터 | `Sources/FanCamApp`, `Sources/fancam` | 화면과 명령줄. 사용자의 조작을 받아 포트를 부른다 | 코어, 그리고 조립 지점에서만 `FanCamMedia` |

### 지킬 것

1. `FanCamCore`는 Foundation과 Synchronization만 import한다. AVFoundation, Vision, Core ML, SwiftUI, AppKit을 쓰지 않는다.
2. 파일, 영상, 모델, 외부 프로그램을 건드리는 일은 포트로 정의하고 `FanCamMedia`에서 구현한다. 새 기능이 바깥 세계를 써야 하면 포트부터 만든다.
3. 판단과 계산은 코어에 둔다. 어댑터는 포트를 구현하는 데 필요한 변환만 한다. 예: 임시 문서 이름을 짓는 규칙은 코어(`WorkFolderNaming`), 그 이름의 파일이 있는지 보는 일은 어댑터(`FileWorkFolderStore`).
4. 앱 모델(`AppModel`)과 화면은 포트(`AppDependencies`)만 쓴다. 어댑터의 타입 이름을 쓰지 않는다.
5. 포트에 구현을 끼우는 곳은 조립 지점 하나다. 앱은 `Sources/FanCamApp/Composition.swift`의 `AppDependencies.live()`다. 앱에서 `import FanCamMedia`는 이 파일과 화면 검증(`UITest.swift`)에만 둔다.
6. `FanCamMedia`는 SwiftUI와 AppKit을 모른다.
7. 코어의 규칙은 영상 파일 없이 합성 데이터로 테스트한다(`Tests/FanCamCoreTests`). 어댑터는 실제 파일로 테스트한다(`Tests/FanCamMediaTests`).

### 점검

```sh
Tools/check-architecture.sh
```

import를 보고 위 1, 5, 6번을 점검한다. 코드를 고친 뒤 테스트와 함께 돌린다.

## 그 밖의 규칙

- 원본 영상은 수정하지 않는다. 복사, 변환, 내보내기는 모두 새 파일을 만든다.
- 시간은 프레임의 Presentation Timestamp로 다룬다. 프레임 번호와 고정 프레임레이트를 가정하지 않는다.
- 다른 사람으로 넘어가느니 추적을 멈춘다. 확신이 없으면 끊긴 구간으로 남긴다.
- 모든 처리는 이 Mac 안에서 한다. 앱을 실행할 때 Python을 쓰지 않는다.
- 문서는 `Documentation/`에 두고 코드와 함께 고친다. 다이어그램은 Mermaid로 그린다.

## 빌드와 확인

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build -c release
swift test
Tools/check-architecture.sh
Tools/install-app.sh --run     # /Applications/AutoFanCam.app 으로 설치하고 실행
```

화면은 검증 모드로 확인한다. 방법은 `Documentation/implementation-plan.md`의 "화면 검증"에 있다.
