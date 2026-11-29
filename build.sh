#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

mode="${1:-}"
case "$mode" in
    "") architectures=("$(uname -m)") ;;
    --release) architectures=(arm64 x86_64) ;;
    *) echo "用法：$0 [--release]" >&2; exit 2 ;;
esac

sign_identity="${CAT_LIGHT_SIGN_IDENTITY:-${BLECONTROL_SIGN_IDENTITY:--}}"
mkdir -p build

for arch in "${architectures[@]}"; do
    output="build/$arch"
    mkdir -p "$output"
    target="$arch-apple-macosx13.0"
    swiftc -module-cache-path "$output/module-cache" -target "$target" -O -o "$output/cat-light" \
        CatLightApp.swift DesktopPet.swift ControlView.swift ContentView.swift BLEManager.swift \
        AgentMonitor.swift LANControl.swift HookConfiguration.swift AgentHook.swift LampTiming.swift LampModule.swift
    swiftc -module-cache-path "$output/module-cache" -target "$target" -O -o "$output/agent-lamp-hook" \
        HookMain.swift AgentHook.swift
done

app="build/cat-light.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
if [[ "$mode" == "--release" ]]; then
    lipo -create build/arm64/cat-light build/x86_64/cat-light -output "$app/Contents/MacOS/cat-light"
    lipo -create build/arm64/agent-lamp-hook build/x86_64/agent-lamp-hook -output "$app/Contents/Resources/agent-lamp-hook"
else
    cp "$output/cat-light" "$app/Contents/MacOS/"
    cp "$output/agent-lamp-hook" "$app/Contents/Resources/"
fi
cp Info.plist "$app/Contents/Info.plist"
cp Resources/github-mark.svg Resources/octicons-LICENSE.txt Resources/AppIcon.icns "$app/Contents/Resources/"

if [[ "${CAT_LIGHT_VERSION:-}" != "" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $CAT_LIGHT_VERSION" "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $CAT_LIGHT_VERSION" "$app/Contents/Info.plist"
fi

codesign --force --sign "$sign_identity" "$app/Contents/Resources/agent-lamp-hook"
codesign --force --sign "$sign_identity" "$app"
codesign --verify --deep --strict "$app"

if [[ "$mode" == "--release" ]]; then
    lipo "$app/Contents/MacOS/cat-light" -verify_arch arm64 x86_64
    lipo "$app/Contents/Resources/agent-lamp-hook" -verify_arch arm64 x86_64
    mkdir -p build/release
    archive="build/release/cat-light-macos-universal.zip"
    rm -f "$archive"
    ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
    (cd build/release && shasum -a 256 cat-light-macos-universal.zip > cat-light-macos-universal.zip.sha256)
fi

echo "构建完成：$app"
