#!/bin/bash
set -e

APP_NAME="VoxSRT"
BUNDLE="${APP_NAME}.app"
DIR="$(cd "$(dirname "$0")" && pwd)"

echo "▶ 停止已运行的 ${APP_NAME}..."
pkill -x "${APP_NAME}" 2>/dev/null && sleep 0.5 || true

echo "▶ 编译中 (Release)..."
cd "${DIR}"
swift build -c release 2>&1 | grep -v "^Build complete\|^warning: 'AVSpeech"

echo "▶ 创建 .app 包..."
rm -rf "${BUNDLE}"
mkdir -p "${BUNDLE}/Contents/MacOS"
mkdir -p "${BUNDLE}/Contents/Resources"

cp ".build/release/${APP_NAME}" "${BUNDLE}/Contents/MacOS/${APP_NAME}"

cat > "${BUNDLE}/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>VoxSRT</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.voxsrt</string>
    <key>CFBundleName</key>
    <string>VoxSRT</string>
    <key>CFBundleDisplayName</key>
    <string>VoxSRT 字幕转音频</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSSupportsAutomaticTermination</key>
    <true/>
    <key>NSSupportsSuddenTermination</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>用于录制参考音频以克隆声音</string>
</dict>
</plist>
PLIST

echo "▶ 签名 (ad-hoc)..."
codesign --force --deep --sign - "${BUNDLE}" 2>/dev/null || true

echo "▶ 启动 ${APP_NAME}..."
open "${BUNDLE}"
echo "✓ 完成"
