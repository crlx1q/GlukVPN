#!/usr/bin/env bash
# Standard Flutter Android build (ARM64), for a separate QA app ID.
# Run from the package root with Flutter, Rust, Python, Java, Android SDK and
# the official Android NDK r28c available. No production signing secrets.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME to the official Android NDK}"
NDK_HOST="${NDK_HOST_TAG:-linux-x86_64}"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$NDK_HOST/bin/aarch64-linux-android26-clang"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
CARGO_TARGET_DIR="$work/target" cargo build --manifest-path "$root/rust-core/Cargo.toml" --release --locked --target aarch64-linux-android
mkdir "$work/app"
cp -R "$root/flutter-client/." "$work/app/"
cd "$work/app"
bash "$root/scripts/prepare-android.sh" "$work/target/aarch64-linux-android/release/libglukvpn_core.so"
flutter pub get --enforce-lockfile
python3 "$root/scripts/stage-wireguard-android.py" "$work/app"
python3 "$root/scripts/align-gradle.py" "$work/app"
flutter pub get
flutter build apk --release --target-platform android-arm64 --split-per-abi --no-pub --dart-define=GLUK_REQUIRE_RUST=true --dart-define=ALLOW_BETA_CHANNEL=true
cp "build/app/outputs/flutter-apk/app-arm64-v8a-release.apk" "$root/GlukVPN-Flutter-Rust-1.7.0-arm64-QA.apk"
