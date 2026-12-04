# Releases

This document describes how **pock-live** releases are prepared. `pock-live` is an unofficial fork under the [MIT License](LICENSE.md), derived from **Pock Community** (which comes from **Pock** / `pock.app`).

## Build & Package (`pock-live.pkg`)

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

3. Ad-hoc sign and build `pock-live.pkg`:

```sh
APP_PATH="$BUILD_DIR/Build/Products/Release/Pock.app"
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"
pkgbuild \
  --component "$APP_PATH" \
  --install-location /Applications \
  --identifier io.github.kalech7.pock-community.pkg \
  ./pock-live.pkg
```

4. Build & install bundled custom `.pock` widgets (`Pomodoro`, `GitBranch`, `EqualizerMusic`, `SystemMonitor`):

```sh
./scripts/build_widgets.sh
```

## Publishing a Release

1. Update version numbers (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`), `CHANGELOG.md`, and `README.md`.
2. Commit changes, create an annotated git tag (e.g., `v0.10.1-20`), and push commits + tag:

```sh
git tag -a v0.10.1-20 -m "Release pock-live 0.10.1-20"
git push origin main --tags
```

3. Create a GitHub Release (via GitHub Web UI or `gh release create v0.10.1-20 ./pock-live.pkg --notes-file .github/RELEASE_TEMPLATE.md`) and attach `pock-live.pkg`.

## Attribution

Original MIT license, copyright notices, and attribution to Pock Community and Pock (`pock.app`) are preserved in [LICENSE.md](LICENSE.md).
