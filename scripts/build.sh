#!/bin/bash
# Builds build/ClaudeDive.app and build/dive-check. Needs only the Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
SDKS=/Library/Developer/CommandLineTools/SDKs
SDK="${SDK:-$SDKS/MacOSX26.5.sdk}"
[ -d "$SDK" ] || SDK="$(xcrun --show-sdk-path)"
OUT=build; OBJ=build/obj
mkdir -p "$OBJ"
FAST=Sources/ClaudeDiveFast
FLAGS=(-I "$FAST" -sdk "$SDK" -target arm64-apple-macosx26.0 -swift-version 5 -O -wmo)

# Skip anything whose sources haven't changed.
stale() { [ ! -e "$1" ] || [ -n "$(find "${@:2}" scripts/build.sh -newer "$1" -print -quit)" ]; }

if stale "$OBJ/libClaudeDiveFast.a" "$FAST"; then
  clang++ -O3 -mcpu=apple-m1 -std=c++20 -Wall -isysroot "$SDK" -mmacosx-version-min=26.0 -c "$FAST/fast.cpp" -o "$OBJ/fast.o"
  rm -f "$OBJ/libClaudeDiveFast.a"; ar -crs "$OBJ/libClaudeDiveFast.a" "$OBJ/fast.o"
fi
if stale "$OBJ/libClaudeDiveCore.a" Sources/ClaudeDiveCore "$FAST"; then
swiftc "${FLAGS[@]}" -parse-as-library -module-name ClaudeDiveCore -emit-module -emit-module-path "$OBJ/ClaudeDiveCore.swiftmodule" \
  -emit-library -static -o "$OBJ/libClaudeDiveCore.a" Sources/ClaudeDiveCore/*.swift
fi

CHECK=""
if stale "$OUT/dive-check" Sources/dive-check "$OBJ/libClaudeDiveCore.a"; then
swiftc "${FLAGS[@]}" -I "$OBJ" -L "$OBJ" -lClaudeDiveCore -lClaudeDiveFast -o "$OUT/dive-check" Sources/dive-check/*.swift & CHECK=$!
fi
APP="$OUT/ClaudeDive.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc "${FLAGS[@]}" -I "$OBJ" -L "$OBJ" -lClaudeDiveCore -lClaudeDiveFast -o "$APP/Contents/MacOS/ClaudeDive" Sources/ClaudeDive/*.swift & MAIN=$!
if [ -n "$CHECK" ]; then wait "$CHECK"; fi
wait $MAIN

cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ ! -f "$OUT/AppIcon.icns" ] || [ scripts/icon.swift -nt "$OUT/AppIcon.icns" ]; then
  swiftc -sdk "$SDK" -swift-version 5 -o "$OBJ/icon" scripts/icon.swift
  rm -rf "$OUT/AppIcon.iconset"; mkdir -p "$OUT/AppIcon.iconset"
  "$OBJ/icon" "$OUT/AppIcon.iconset"
  iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"
fi
cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# A stable signature keeps macOS permissions across rebuilds; ad-hoc ones are asked again each time.
ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')}"
codesign --force --options runtime --entitlements Resources/ClaudeDive.entitlements --sign "${ID:--}" "$APP"
echo "Built $APP"
