#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="Keyfurl"
PLIST_PATH="Info.plist"
PLIST_VERSION="$(plutil -extract CFBundleShortVersionString raw "$PLIST_PATH")"
RAW_VERSION="${1:-${VERSION:-$PLIST_VERSION}}"
VERSION="${RAW_VERSION#v}"

if [[ "$VERSION" != "$PLIST_VERSION" ]]; then
    echo "错误：发版版本号 ($VERSION) 与 Info.plist 的 CFBundleShortVersionString ($PLIST_VERSION) 不一致。" >&2
    exit 1
fi

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUT_DIR="${OUT_DIR:-$PWD/release}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/keyfurl-release.XXXXXX")"
MOUNT_DIR=""

cleanup() {
    if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
        hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "==> 准备构建 ${APP_NAME} v${VERSION} (Universal: arm64 + x86_64)"

# 分别编译 arm64 与 x86_64，避免独立 Command Line Tools 下多 --arch 触发 xcbuild 报错。
echo "==> 编译 arm64 Release..."
swift build -c release --arch arm64 --product "$APP_NAME"
ARM64_BIN="$(swift build -c release --arch arm64 --show-bin-path)/$APP_NAME"

echo "==> 编译 x86_64 Release..."
swift build -c release --arch x86_64 --product "$APP_NAME"
X86_64_BIN="$(swift build -c release --arch x86_64 --show-bin-path)/$APP_NAME"

test -x "$ARM64_BIN"
test -x "$X86_64_BIN"

APP_BUNDLE="$WORK_DIR/${APP_NAME}.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
mkdir -p "$MACOS_DIR" "$RESOURCES"

echo "==> 使用 lipo 合并 Universal Binary..."
lipo -create "$ARM64_BIN" "$X86_64_BIN" -output "$MACOS_DIR/$APP_NAME"
chmod 755 "$MACOS_DIR/$APP_NAME"

ARCHS="$(lipo -archs "$MACOS_DIR/$APP_NAME")"
echo "    合并结果架构: $ARCHS"
[[ "$ARCHS" == *"arm64"* && "$ARCHS" == *"x86_64"* ]] || {
    echo "错误：合并后的可执行文件缺少目标架构 ($ARCHS)。" >&2
    exit 1
}

echo "==> 组装应用包与资源..."
cp "$PLIST_PATH" "$CONTENTS/Info.plist"
cp Assets/Keyfurl.icns Assets/Brand/keyfurl-*.png "$RESOURCES/"
cp Sources/KeyfurlCore/Resources/English.strings "$RESOURCES/"

echo "==> 校验应用包结构、权限边界与图标资源..."
plutil -lint "$CONTENTS/Info.plist" Keyfurl-iCloud.entitlements >/dev/null
plutil -lint "$RESOURCES/English.strings" >/dev/null
cmp Sources/KeyfurlCore/Resources/English.strings "$RESOURCES/English.strings"
test -z "$(find "$CONTENTS" \( -name '*.sh' -o -name '*.swift' -o -name 'WindowProbe*' -o -name 'Smoke' -o -name 'Measure' \) -print -quit)"
test "$(plutil -extract LSUIElement raw "$CONTENTS/Info.plist")" = true
test "$(plutil -extract LSMinimumSystemVersion raw "$CONTENTS/Info.plist")" = 14.0
test ! -e "$CONTENTS/embedded.provisionprofile"
test -f "$RESOURCES/$(plutil -extract CFBundleIconFile raw "$CONTENTS/Info.plist")"

for arch in arm64 x86_64; do
    otool -arch "$arch" -l "$MACOS_DIR/$APP_NAME" | grep -qE 'minos 14\.0$'
    ! otool -arch "$arch" -L "$MACOS_DIR/$APP_NAME" | grep -qE 'XCTest|Testing\.framework'
    ! nm -arch "$arch" -u "$MACOS_DIR/$APP_NAME" | grep -qE '(_system$|_popen$|_posix_spawn|NSAppleScript|NSTask|_execv|Foundation.*ProcessC)'
done
! grep -RE '^import (AppKit|SwiftUI|Carbon)' Sources/KeyfurlCore
swift Scripts/VerifyAssets.swift "$RESOURCES"

echo "==> 代码签名 (SIGN_IDENTITY=${SIGN_IDENTITY})..."
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --options runtime "$APP_BUNDLE"
else
    codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$APP_BUNDLE"
fi

echo "==> 严格验签..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

mkdir -p "$OUT_DIR"
ZIP_NAME="${APP_NAME}-${VERSION}-universal.zip"
DMG_NAME="${APP_NAME}-${VERSION}-universal.dmg"
ZIP_PATH="$OUT_DIR/$ZIP_NAME"
DMG_PATH="$OUT_DIR/$DMG_NAME"
rm -f "$ZIP_PATH" "$DMG_PATH" "$OUT_DIR/SHA256SUMS.txt"

echo "==> 打包 ZIP: $ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> 解压复验 ZIP..."
ZIP_VERIFY_DIR="$WORK_DIR/zip-verify"
mkdir -p "$ZIP_VERIFY_DIR"
ditto -x -k "$ZIP_PATH" "$ZIP_VERIFY_DIR"
test -d "$ZIP_VERIFY_DIR/${APP_NAME}.app"
codesign --verify --deep --strict --verbose=1 "$ZIP_VERIFY_DIR/${APP_NAME}.app"
ZIP_ARCHS="$(lipo -archs "$ZIP_VERIFY_DIR/${APP_NAME}.app/Contents/MacOS/$APP_NAME")"
[[ "$ZIP_ARCHS" == *"arm64"* && "$ZIP_ARCHS" == *"x86_64"* ]]

echo "==> 打包 DMG: $DMG_NAME"
DMG_STAGING="$WORK_DIR/dmg-staging"
mkdir -p "$DMG_STAGING"
ditto "$APP_BUNDLE" "$DMG_STAGING/${APP_NAME}.app"
ln -s /Applications "$DMG_STAGING/Applications"

created=0
for attempt in 1 2 3; do
    if hdiutil create -volname "${APP_NAME} ${VERSION}" \
        -srcfolder "$DMG_STAGING" \
        -ov -format UDZO -imagekey zlib-level=9 \
        "$DMG_PATH"; then
        created=1
        break
    fi
    echo "    hdiutil create 第 ${attempt} 次重试..." >&2
    sleep 2
done
[[ "$created" -eq 1 ]] || {
    echo "错误：无法创建 DMG 镜像。" >&2
    exit 1
}

echo "==> 校验 DMG 完整性与内部签名..."
hdiutil verify "$DMG_PATH" >/dev/null
MOUNT_DIR="$WORK_DIR/dmg-mount"
mkdir -p "$MOUNT_DIR"
hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MOUNT_DIR" >/dev/null
test -d "$MOUNT_DIR/${APP_NAME}.app"
test -L "$MOUNT_DIR/Applications"
test "$(readlink "$MOUNT_DIR/Applications")" = "/Applications"
codesign --verify --deep --strict --verbose=1 "$MOUNT_DIR/${APP_NAME}.app"
hdiutil detach "$MOUNT_DIR" >/dev/null
MOUNT_DIR=""

echo "==> 生成并自校验 SHA256SUMS.txt..."
(
    cd "$OUT_DIR"
    shasum -a 256 "$ZIP_NAME" "$DMG_NAME" > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
)

echo "==> 发版产物生成完毕："
ls -lh "$ZIP_PATH" "$DMG_PATH" "$OUT_DIR/SHA256SUMS.txt"
