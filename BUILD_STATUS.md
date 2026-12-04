# Build Status

## Summary

**pock-live** builds successfully in the local development environment with full Xcode (`Xcode 27.2`) selected through `DEVELOPER_DIR` and CocoaPods installed.

`pock-live` is an unofficial fork under the [MIT License](LICENSE.md), derived from **Pock Community** (which comes from **Pock** / `pock.app`).

## Detected Project Setup

- Language: Swift, with Objective-C bridging/private framework code.
- Platform: macOS app for Touch Bar Macs.
- Build system: Xcode workspace (`Pock.xcworkspace`).
- Dependency manager: CocoaPods (`PockKit`, `Magnet`, `Zip`, transitive `Sauce`, `TinyConstraints`).
- App display name: `pock-live`.
- Bundle identifier: `io.github.kalech7.pock-community` (preserved for compatibility with existing preferences and Accessibility permissions).

## Verified Commands

```sh
pod install
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -workspace Pock.xcworkspace -scheme Pock -configuration Release build CODE_SIGNING_ALLOWED=NO MACOSX_DEPLOYMENT_TARGET=12.0
```
