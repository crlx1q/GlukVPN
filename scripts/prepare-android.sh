#!/usr/bin/env bash
# Run in the separate copy of flutter-client, not on the production checkout.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$(pwd -P)"
test -f "$APP/pubspec.yaml"
test -f "$APP/android_overrides/AndroidManifest.xml"
if [ ! -d "$APP/android" ]; then
 S="$(mktemp -d)"
 trap 'rm -rf "$S"' EXIT
 flutter create --no-pub --platforms=android --org tech.gluk --project-name glukvpn "$S"
 cp -R "$S/android" "$APP/android"
 mkdir -p "$APP/android/app/src/main/kotlin/tech/gluk/glukvpn"
 cp "$APP/android_overrides/AndroidManifest.xml" "$APP/android/app/src/main/AndroidManifest.xml"
 cp -R "$APP/android_overrides/res/." "$APP/android/app/src/main/res/"
 cp "$APP/android_overrides/kotlin/"*.kt "$APP/android/app/src/main/kotlin/tech/gluk/glukvpn/"
 python3 "$ROOT/scripts/scaffold-android.py" "$APP/android"
fi
python3 "$ROOT/scripts/configure-packaging-cmake.py" "$APP/android"
LIB="$1"
test -f "$LIB"
mkdir -p "$APP/android/app/src/main/jniLibs/arm64-v8a"
cp "$LIB" "$APP/android/app/src/main/jniLibs/arm64-v8a/libglukvpn_core.so"
