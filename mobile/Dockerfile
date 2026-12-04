FROM ghcr.io/cirruslabs/flutter:stable

WORKDIR /app

COPY pubspec.* ./
RUN flutter pub get

COPY . .
RUN flutter build apk --release

# Output APK is at: /app/build/app/outputs/flutter-apk/app-release.apk
CMD ["sh", "-c", "ls -lh /app/build/app/outputs/flutter-apk/app-release.apk"]
