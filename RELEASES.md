# Releases

This document describes how **pock-live** releases are prepared. `pock-live` is an unofficial fork under the [MIT License](LICENSE.md), derived from **Pock Community** (which comes from **Pock** / `pock.app`).

## Build & Package

1. Install CocoaPods dependencies:

```sh
pod install
```

2. Build Release:

```sh
BUILD_DIR="$(mktemp -d /tmp/pock-live-build.XXXXXX)"
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -workspace Pock.xcworkspace \
  -scheme Pock \
  -configuration Release \
  -derivedDataPath "$BUILD_DIR" \
  build \
  CODE_SIGNING_ALLOWED=NO \
  MACOSX_DEPLOYMENT_TARGET=12.0
```

3. Sign locally and build `pock-live.pkg`:

```sh
APP_PATH="$BUILD_DIR/Build/Products/Release/Pock.app"
codesign --force --deep --sign - "$APP_PATH"
pkgbuild --component "$APP_PATH" --install-location /Applications --identifier io.github.kalech7.pock-community.pkg ./pock-live.pkg
```

## Attribution

Original MIT license, copyright notices, and attribution to Pock Community and Pock (`pock.app`) are preserved in [LICENSE.md](LICENSE.md).
