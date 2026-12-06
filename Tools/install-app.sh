#!/bin/zsh
# AutoFanCam을 릴리스로 빌드해 앱 번들로 묶고 /Applications에 설치한다.
#
#   Tools/install-app.sh            빌드, 설치
#   Tools/install-app.sh --run      빌드, 설치, 실행
#
# 번들에는 실행 파일과 검출 모델(Models/yolo11s.mlpackage, 있으면)을 넣는다.
# 서명은 이 Mac에서만 쓰는 임시 서명(ad-hoc)이다.
set -euo pipefail
cd "$(dirname "$0")/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_NAME="AutoFanCam"
DESTINATION="${FANCAM_INSTALL_DIR:-/Applications}/$APP_NAME.app"
STAGE="$(mktemp -d)/$APP_NAME.app"
# 버전은 저장소의 VERSION 파일에서 읽는다(CalVer YYYY.M.PATCH, README 참고).
VERSION="$(tr -d " \n" < "$(dirname "$0")/../VERSION")"
BUILD="$(date +%Y%m%d%H%M)"

swift build -c release --product FanCamApp

mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp .build/release/FanCamApp "$STAGE/Contents/MacOS/$APP_NAME"
if [[ -d Models/yolo11s.mlpackage ]]; then
  mkdir -p "$STAGE/Contents/Resources/Models"
  cp -R Models/yolo11s.mlpackage "$STAGE/Contents/Resources/Models/"
else
  echo "경고: Models/yolo11s.mlpackage가 없습니다. 앱은 Vision 검출기를 씁니다." >&2
fi

cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>local.autofancam.app</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleDevelopmentRegion</key><string>ko</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$STAGE" >/dev/null

# 실행 중이면 끝낸 뒤 바꾼다.
pkill -x "$APP_NAME" 2>/dev/null && sleep 1 || true
rm -rf "$DESTINATION"
cp -R "$STAGE" "$DESTINATION"
rm -rf "$(dirname "$STAGE")"
echo "설치했습니다: $DESTINATION (버전 $VERSION, 빌드 $BUILD)"

if [[ "${1:-}" == "--run" ]]; then
  open "$DESTINATION"
fi
