#!/bin/sh
# 사람 검출 모델을 Core ML 패키지로 변환한다. 개발할 때 한 번만 실행한다. 앱과 CLI의 실행에는 Python이 필요 없다.
#
# 사용법: Tools/detector/convert.sh [모델 이름 ...]   (기본: yolo11s yolo11m)
# 결과:   Models/<모델 이름>.mlpackage  (git에 넣지 않는다)
#
# numpy와 torch의 버전을 고정한다. 최신 조합에서는 coremltools의 변환이 실패했다(2026-12).
# uv가 임시 환경에 ultralytics와 coremltools를 설치한다. Ultralytics YOLO의 코드와 가중치는 AGPL-3.0이다.
set -eu
cd "$(dirname "$0")/../../Models"
[ $# -eq 0 ] && set -- yolo11s yolo11m
# 입력 크기. 640이 아니면 결과 이름에 크기를 붙인다(예: yolo11s-480.mlpackage).
size="${FANCAM_IMGSZ:-640}"
for name in "$@"; do
  if [ "$size" != 640 ] && [ -d "$name.mlpackage" ]; then mv "$name.mlpackage" "$name.mlpackage.keep"; fi
  uv run --python 3.11 --with ultralytics --with coremltools --with 'numpy<2' --with 'torch==2.5.1' --with 'torchvision==0.20.1' python - "$name" "$size" <<'PY'
import sys
from ultralytics import YOLO
# nms=True: 겹친 박스를 걸러 내는 단계까지 모델에 넣어 Vision이 박스 목록을 바로 돌려주게 한다.
YOLO(sys.argv[1] + ".pt").export(format="coreml", nms=True, imgsz=int(sys.argv[2]))
PY
  rm -f "$name.pt"
  if [ "$size" != 640 ]; then
    rm -rf "$name-$size.mlpackage"
    mv "$name.mlpackage" "$name-$size.mlpackage"
    if [ -d "$name.mlpackage.keep" ]; then mv "$name.mlpackage.keep" "$name.mlpackage"; fi
  fi
done
