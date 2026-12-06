#!/bin/zsh
# 헥사고날 구조의 의존 규칙을 소스의 import로 점검한다. 어기면 0이 아닌 값으로 끝난다.
#
#   Tools/check-architecture.sh
#
# 규칙은 AGENTS.md의 "아키텍처"에 있다.
set -uo pipefail
cd "$(dirname "$0")/.."
failed=0

# 1. 코어(도메인, 포트, 응용 규칙)는 Foundation과 Synchronization만 쓴다.
bad=$(grep -rnE '^\s*(@testable\s+)?import\s+' Sources/FanCamCore --include='*.swift' | grep -vE 'import (Foundation|Synchronization)\s*$' || true)
if [[ -n "$bad" ]]; then
  echo "규칙 위반: FanCamCore는 Foundation, Synchronization만 import한다."; echo "$bad"; failed=1
fi

# 2. 코어는 어댑터(FanCamMedia)와 구동 어댑터(앱, CLI)를 모른다.
bad=$(grep -rnE 'import\s+(FanCamMedia|FanCamApp|SwiftUI|AppKit|AVFoundation|AVKit|Vision|CoreML|CoreImage|CoreMedia)' Sources/FanCamCore --include='*.swift' || true)
if [[ -n "$bad" ]]; then
  echo "규칙 위반: FanCamCore가 바깥 계층이나 Apple 미디어 프레임워크를 import한다."; echo "$bad"; failed=1
fi

# 3. 어댑터(FanCamMedia)는 화면 기술을 모른다.
bad=$(grep -rnE 'import\s+(SwiftUI|AppKit|FanCamApp)' Sources/FanCamMedia --include='*.swift' || true)
if [[ -n "$bad" ]]; then
  echo "규칙 위반: FanCamMedia가 화면 기술을 import한다."; echo "$bad"; failed=1
fi

# 4. 앱에서 어댑터의 이름을 아는 파일은 정해져 있다. 그 밖의 파일(앱 모델, 화면)은 포트만 쓴다.
allowed='Sources/FanCamApp/(Composition|UITest)\.swift'
bad=$(grep -rnE 'import\s+FanCamMedia' Sources/FanCamApp --include='*.swift' | grep -vE "$allowed" || true)
if [[ -n "$bad" ]]; then
  echo "규칙 위반: 앱은 Composition.swift(조립)와 UITest.swift(화면 검증)에서만 FanCamMedia를 import한다."; echo "$bad"; failed=1
fi

if [[ $failed -eq 0 ]]; then echo "아키텍처 규칙을 지킵니다."; fi
exit $failed
