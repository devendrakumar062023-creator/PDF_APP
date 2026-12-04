gi#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "Building Flutter Android APK via Docker (with Gradle + Pub caches)..."
docker run --rm \
  --network host \
  -e JAVA_TOOL_OPTIONS="-Djava.net.preferIPv4Stack=true" \
  -v "$SCRIPT_DIR:/app" \
  -v pdfapp-gradle-cache:/root/.gradle \
  -v pdfapp-pub-cache:/root/.pub-cache \
  -v pdfapp-android-sdk:/opt/android-sdk-linux \
  -w /app \
  ghcr.io/cirruslabs/flutter:stable \
  sh -c "rm -f /root/.gradle/wrapper/dists/*/*/*.lck && flutter pub get && flutter build apk --release --target-platform android-arm64"

APK_PATH="$SCRIPT_DIR/build/app/outputs/flutter-apk/app-release.apk"
if [ -f "$APK_PATH" ]; then
  cp "$APK_PATH" "$SCRIPT_DIR/app-release.apk"
  echo "Done! APK saved to: $SCRIPT_DIR/app-release.apk"
  ls -lh "$SCRIPT_DIR/app-release.apk"
else
  echo "APK not found at $APK_PATH"
  exit 1
fi
