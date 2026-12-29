#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
bin="$(swift build --show-bin-path)"
dir="$PWD/.build/smoke"
mkdir -p "$dir"
cp Assets/Brand/*.png "$dir/"
appObjects="$bin/Modules"
if [[ -f "$bin/KeyfurlCore.o" ]]; then
    # Swift Build 输出合并核心对象。只链接现有源文件，避免拾取已删除的旧对象。
    export PACKAGE_RESOURCE_BUNDLE_PATH="$bin"
    objects=("$bin/KeyfurlCore.o")
    appObjects="$bin/../../Intermediates.noindex/Keyfurl.build/Debug/Keyfurl-p.build/Objects-normal/$(uname -m)"
    while IFS= read -r source; do
        objects+=("$appObjects/$(basename "$source" .swift).o")
    done < <(find Sources/Keyfurl -name '*.swift' ! -name Application.swift)
else
    objects=("$bin"/KeyfurlCore.build/*.swift.o)
    for object in "$bin"/Keyfurl.build/*.swift.o; do
        if [[ "$object" != */Application.swift.o ]]; then objects+=("$object"); fi
    done
fi
if [[ "${1:-}" == interaction ]]; then
    # 临时原生测试应用无文档、无外部数据，检查后立即退出并删除。
    work=$(mktemp -d "$dir/interaction.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    probe="$work/WindowProbe.app"
    mkdir -p "$probe/Contents/MacOS"
    swiftc -target "$(uname -m)-apple-macosx14.0" Scripts/WindowProbe.swift -o "$probe/Contents/MacOS/WindowProbe"
    plist="$probe/Contents/Info.plist"
    plutil -create xml1 "$plist"
    plutil -insert CFBundleIdentifier -string "app.keyfurl.WindowProbe.$(uuidgen)" "$plist"
    plutil -insert CFBundleExecutable -string WindowProbe "$plist"
    plutil -insert CFBundlePackageType -string APPL "$plist"
    plutil -insert LSMinimumSystemVersion -string 14.0 "$plist"
    codesign --force --sign - "$probe"
    swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -parse-as-library \
        -I "$appObjects" -I "$bin" "${objects[@]}" \
        Scripts/Interaction.swift -o "$work/Interaction"
    "$work/Interaction" "$probe"
    exit 0
fi
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -parse-as-library \
    -I "$appObjects" -I "$bin" "${objects[@]}" \
    Scripts/Smoke.swift -o "$dir/Smoke"
if [[ "${1:-}" == offline ]]; then
    "$dir/Smoke" --offline
else
    "$dir/Smoke" "$dir"
fi
