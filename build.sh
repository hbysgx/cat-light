#!/bin/bash
# 编译并打包 BLEControl.app
set -e
cd "$(dirname "$0")"

mkdir -p build
swiftc -O -o build/BLEControl BLEControlApp.swift ContentView.swift BLEManager.swift

APP="build/BLEControl.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp build/BLEControl "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

echo "构建完成：$APP"
echo "运行：open \"$APP\""
