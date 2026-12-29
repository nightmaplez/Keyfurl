#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if xcrun --find xctest >/dev/null 2>&1; then
    exec swift test
fi

# 独立 Command Line Tools 没有苹果的 XCTest.framework。仅测试时编译 Swift 官方实现。
echo '未找到 xctest，使用 swift-corelibs-xctest 运行核心测试。'
swift build --target KeyfurlCore
bin=$(swift build --show-bin-path)
target="$(uname -m)-apple-macosx14.0"
revision=18494ea84411109c3bc124fe94d93ac2521b30d4
cache="$PWD/.build/xctest/$revision"
sourceDir="$cache/swift-corelibs-xctest"
modules="$cache/$target"
mkdir -p "$modules"
if [[ ! -d "$sourceDir/.git" ]]; then
    git -c advice.detachedHead=false clone --quiet --depth 1 --branch swift-6.3.2-RELEASE \
        https://github.com/swiftlang/swift-corelibs-xctest.git "$sourceDir"
fi
if [[ "$(git -C "$sourceDir" rev-parse HEAD)" != "$revision" ]] ||
   [[ -n "$(git -C "$sourceDir" status --porcelain -- Sources)" ]]; then
    echo "XCTest 源码校验失败，请移除 $sourceDir 后重试。" >&2
    exit 1
fi
version="$modules $(swiftc --version 2>&1)"
if [[ ! -f "$modules/libXCTest.dylib" || ! -f "$modules/XCTest.swiftmodule" ||
      "$(cat "$modules/version" 2>/dev/null || true)" != "$version" ]]; then
    sources=()
    while IFS= read -r path; do
        sources+=("$sourceDir/$path")
    done < <(git -C "$sourceDir" ls-files 'Sources/*.swift')
    swiftc -swift-version 5 -target "$target" -D USE_FOUNDATION_FRAMEWORK \
        -whole-module-optimization -suppress-warnings -module-name XCTest \
        -emit-module -emit-module-path "$modules/XCTest.swiftmodule" \
        -emit-library -o "$modules/libXCTest.dylib" "${sources[@]}"
    printf '%s\n' "$version" > "$modules/version"
fi

# 先从源码登记同步 XCTest 方法，再对照编译器解析出的完整方法名单，避免格式变化导致漏测。
tests=()
while IFS= read -r -d '' path; do
    tests+=("$path")
done < <(find Tests/KeyfurlCoreTests -name '*.swift' -type f -print0)
if (( ${#tests[@]} == 0 )); then
    echo '未找到 KeyfurlCoreTests 测试源文件。' >&2
    exit 1
fi
work=$(mktemp -d "$cache/run.XXXXXX")
trap 'rm -rf "$work"' EXIT
for file in "${tests[@]}"; do
    swiftc -frontend -dump-parse "$file" | awk -F'"' '/\(func_decl / && $2 ~ /^test/ { print $2 }'
done | sort > "$work/expected"

awk '
    BEGIN { print "import XCTest\nXCTMain([" }
    FNR == 1 { suite = "" }
    /^[[:space:]]*final class [A-Za-z_][A-Za-z0-9_]*: *XCTestCase *\{/ {
        suite = $3
        sub(/:$/, "", suite)
    }
    /^[[:space:]]*func test[A-Za-z0-9_]*\(\) *(throws *)?\{/ && suite {
        if (suite != previous) {
            if (previous) print "]),"
            print "testCase(["
            previous = suite
        }
        name = $2
        sub(/\(.*/, "", name)
        printf "    (\"%s\", %s.%s),\n", name, suite, name
    }
    END { if (previous) print "]),"; print "])" }
' "${tests[@]}" > "$work/main.swift"
awk -F'"' '/^    \("/ { print $2 "()" }' "$work/main.swift" | sort > "$work/registered"
if [[ ! -s "$work/expected" ]] || ! diff -u "$work/expected" "$work/registered"; then
    echo '无法完整登记 XCTest。请使用单行 final class Name: XCTestCase { 和 func testName() [throws] { 声明，或选用完整 Xcode。' >&2
    exit 1
fi

# Swift Build 合并核心对象，旧版 SwiftPM 按源文件输出对象。
objects=("$bin"/KeyfurlCore.build/*.swift.o)
if [[ -f "$bin/KeyfurlCore.o" ]]; then
    objects=("$bin/KeyfurlCore.o")
    export PACKAGE_RESOURCE_BUNDLE_PATH="$bin"
fi
swiftc -swift-version 5 -target "$target" -module-name KeyfurlCoreTests \
    -I "$modules" -L "$modules" -lXCTest -I "$bin/Modules" -I "$bin" \
    "${objects[@]}" "${tests[@]}" "$work/main.swift" -o "$work/tests"
"$work/tests"
