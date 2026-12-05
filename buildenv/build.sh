#!/usr/bin/env bash
# Runs inside the build container.
#   /src  : the app/ folder (read-only mount)
#   /out  : artifacts are written here
# Usage: build.sh [android|linux|all]
set -euo pipefail
target="${1:-all}"

rm -rf /work/app && mkdir -p /work/app
# Copy sources without host build outputs / host-specific tool state.
tar -C /src --exclude=./build --exclude=./.dart_tool --exclude=./android/.gradle \
    --exclude=./android/local.properties -cf - . | tar -C /work/app -xf -
cd /work/app

flutter pub get
version=$(grep '^version:' pubspec.yaml | awk '{print $2}' | cut -d+ -f1)

if [[ "$target" == "android" || "$target" == "all" ]]; then
  # One Gradle run: a single universal APK (arm64 + armv7 + x86_64).
  flutter build apk --release
  mkdir -p /out/android
  cp build/app/outputs/flutter-apk/app-release.apk "/out/android/ideas-tracker-${version}.apk"
fi

if [[ "$target" == "linux" || "$target" == "all" ]]; then
  flutter build linux --release
  mkdir -p /out/linux
  tar -C build/linux/x64/release -czf "/out/linux/ideas-tracker-${version}-linux-x64.tar.gz" bundle
fi

ls -la /out/*
