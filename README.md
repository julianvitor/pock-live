# pock-live

`pock-live` is a macOS Touch Bar app and an unofficial fork under the [MIT License](LICENSE.md), derived from **Pock Community**, which comes from the original **Pock** (`pock.app`).

This fork preserves the original MIT license, copyright notices, and attribution while keeping the project usable and customizable for Touch Bar MacBook models.

## Features

- **Edge Glow**: Surrounding light effect along the Touch Bar edges that illuminates automatically when the Touch Bar is awake/lit, with **Solid color** (customizable color picker) and animated **Rainbow** modes in **Preferences**.
- **Built-in Widgets & Layout**: Weather, AI Activity, Status, AWS Status, Audio Output, Next Meeting reminder, and custom `.pock` widget support via **Organize Widgets…** and **Customize pock-live…**.
- **No Telemetry**: Analytics and crash-reporting dependencies are not included.

## Installation

1. Build from source or install via the generated `.pkg` / `./scripts/install_app.sh`.
2. Open **pock-live** (`Pock.app` in `/Applications`).
3. Grant **Accessibility** permission in **System Settings > Privacy & Security > Accessibility** if prompted.

## Build Instructions

Requirements:

- macOS with full Xcode installed (`/Applications/Xcode.app`).
- CocoaPods installed (`brew install cocoapods`).

```sh
pod install
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -workspace Pock.xcworkspace -scheme Pock -configuration Release build CODE_SIGNING_ALLOWED=NO MACOSX_DEPLOYMENT_TARGET=12.0
```

Open `Pock.xcworkspace`, not `Pock.xcodeproj`, when working in Xcode.

## License & Attribution

Licensed under the **MIT License** — see [LICENSE.md](LICENSE.md).

`pock-live` is a fork of **Pock Community** (`kalech7/pock-community`), originally created as **Pock** (`pock.app`, Copyright (c) 2017 Pierluigi Galdi).
