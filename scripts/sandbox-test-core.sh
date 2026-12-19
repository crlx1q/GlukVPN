#!/usr/bin/env bash
# True Linux Dart/Rust FFI tests of the production Flutter types. No VpnService
# or Win32 pipe is opened, no control server is contacted.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
CARGO_TARGET_DIR="$work/target" cargo test --locked --manifest-path "$root/rust-core/Cargo.toml"
CARGO_TARGET_DIR="$work/target" cargo build --locked --release --manifest-path "$root/rust-core/Cargo.toml"
export GLUK_NATIVE_TEST_LIB="$work/target/release/libglukvpn_core.so"
mkdir "$work/app"
cp -R "$root/flutter-client/." "$work/app/"
cd "$work/app"
flutter pub get --enforce-lockfile
flutter test --no-pub --concurrency=1 --dart-define=GLUK_NATIVE_HOST_TEST=true --dart-define=GLUK_REQUIRE_RUST=true
cp pubspec.desktop.yaml pubspec.yaml
cp pubspec.windows.lock pubspec.lock
flutter pub get --enforce-lockfile
flutter test --no-pub --concurrency=1 --dart-define=GLUK_NATIVE_HOST_TEST=true --dart-define=GLUK_REQUIRE_RUST=true test_windows
