# pock-live

A customizable, telemetry-free macOS Touch Bar experience for Touch Bar MacBook models — built on the [MIT License](LICENSE.md) as an unofficial fork of **Pock Community**, originally created as **Pock** (`pock.app`).

> [!NOTE]
> `pock-live` is an unofficial community fork (`julianvitor/pock-live`). Original copyright notices, attribution, and MIT licensing for **Pock Community** (`kalech7/pock-community`) and **Pock** (`pock.app`, Copyright (c) 2017 Pierluigi Galdi) are preserved in [LICENSE.md](LICENSE.md).

---

## Highlights

- **Notification Edge Glow**: Illuminates the Touch Bar perimeter on incoming macOS notifications using either a customizable **Solid color** (color picker) or animated **Rainbow** mode, with adjustable glow duration and a manual **Test** action in Preferences.
- **Idle Touch Bar Effect**: Displays an ambient visual overlay (`TouchBarIdleEffectView`) after a configurable period of Touch Bar inactivity.
- **Oneko Touch Bar Cat**: Classic `10×10` animated cat (`TouchBarOnekoView`) that walks along the bottom edge of the Touch Bar and rests inside gaps between icons and Dock tiles so widget labels stay readable. Toggleable in Preferences.
- **Four Custom `.pock` Widgets** (`CustomWidgets/`): Universal (`arm64` + `x86_64`) Touch Bar bundles for **Pomodoro**, **Git Branch**, **Equalizer Music**, and **System Monitor** with an expandable full-bar telemetry panel.
- **Built-in Native Widgets & Hardware Controls**: Weather (`76 pt` compact badge), AI Activity, Status (Wi-Fi toggle + Battery -> Activity Monitor + clock), AWS Status, Audio Output switcher (`cable.connector`), Next Meeting reminder, and working native **CoreAudio** / **DisplayServices** volume & brightness controls for `ControlCentre.pock`.
- **Reliable Control Strip Switching**: Clean toggle between **pock-live** and macOS native Control Strip (`fullControlStrip`), customizable primary/secondary strips via **Organize Widgets…**, and zero analytics/telemetry.

---

## Touch Bar Widgets

### Custom `.pock` Widgets (`CustomWidgets/`)

| Widget | Width | What it shows & controls |
| --- | --- | --- |
| **Pomodoro** | `82 pt` | `FOCO` (`25m`), `PAUSA` (`5m`), and `LONGA` (`15m`) countdown pill with progress bar; tap to start/pause, use the cycle button to switch phases, or hold/reset. |
| **Git Branch** | Dynamic | Active repository branch name and dirty working-tree indicator dot; tap to briefly peek at up to 3 recent local branches. |
| **Equalizer Music** | Reactive | Animated live equalizer bars synced to Apple Music, Spotify, and active system audio playback via `MediaRemote` + Now Playing metadata and media controls. |
| **System Monitor** | `78 pt` | Thermal state dot, live CPU sparkline, and `CPU` / `RAM` percentages; tap anywhere on the pill to open the expanded full-bar `SystemMonitorPanel` (CPU load, RAM `GB`, Network ↓/↑ rates, SSD free space, thermal/uptime, Activity Monitor button, and right-side Close button). |

Build and install all custom `.pock` bundles into `~/Library/Application Support/Pock/Widgets/`:

```sh
./scripts/build_widgets.sh
```

### Built-in Native Widgets

| Widget | Behavior |
| --- | --- |
| **Weather** | Compact `76 pt` badge powered by Open-Meteo with temperature, condition description, wind/humidity ticker, tap to open [Windy](https://www.windy.com/), and `Option + Click` for city/unit settings. |
| **Audio Output** | Uses the `cable.connector` Touch Bar icon to open an inline selector panel with a right-side Close button for switching macOS audio outputs. |
| **Status** | Displays Wi-Fi (tap to toggle Wi-Fi), Battery (tap to open Activity Monitor), and customizable date/time formatting. |
| **AI Activity** | Tracks active Codex and Claude Code sessions directly on the Touch Bar ([docs/agent-activity.md](docs/agent-activity.md)). |
| **AWS Status** | Displays EC2/RDS status and local cost estimates from a local AWS CLI profile ([docs/aws-status.md](docs/aws-status.md)). |
| **Next Meeting** | Shows upcoming macOS Calendar events and opens meeting links cleanly. |
| **Control Centre Bridge** | Intercepts `ControlCentre.pock` volume, mute, and brightness controls so they map natively via `CoreAudio` and `DisplayServices`. |

---

## Preferences & Effects

Open **Preferences** from the `pock-live` menu bar icon to configure:

- **Edge Glow**: Enable/disable perimeter lighting, choose **Solid color** or **Rainbow**, pick custom colors, adjust notification glow duration (`1s – 60s`), or click **Test**.
- **Idle Effect**: Toggle ambient Touch Bar overlay and set inactivity delay (`3s – 120s`).
- **Oneko Cat**: Toggle the bottom-edge animated cat on or off.
- **Layout & Debug**: Switch between full-width and Control Strip modes, open **Organize Widgets…**, or enable the debug console. Local rotating logs are written to `~/Library/Logs/pock-live/pock-live.log`.

---

## Installation

### Option A — Installer Package (`pock-live.pkg`)

1. Download or build `pock-live.pkg` and open it to install `Pock.app` into `/Applications`.
2. *(Optional)* Build and install the custom `.pock` widgets with `./scripts/build_widgets.sh`.
3. Launch **pock-live** (`/Applications/Pock.app`).
4. When prompted, grant **Accessibility** permission in **System Settings > Privacy & Security > Accessibility** (plus **Calendar** if using Next Meeting, or **Automation** for Apple Music / Spotify if using Equalizer Music).

### Option B — Build & Install From Source

Requirements:

- macOS on a Touch Bar MacBook (or Xcode Touch Bar Simulator for UI inspection).
- Full **Xcode** installed at `/Applications/Xcode.app`.
- **CocoaPods** (`brew install cocoapods`).

Install the main app into `/Applications/Pock.app` (builds Release and launches it — pass `SKIP_LOCAL_SIGNING=1` if you don't have a `Pock Local Code Signing` certificate, or follow the ad-hoc signing + `pock-live.pkg` steps in [RELEASES.md](RELEASES.md)):

```sh
SKIP_LOCAL_SIGNING=1 ./scripts/install_app.sh
./scripts/build_widgets.sh
```

Or build manually from the CocoaPods workspace (always open `Pock.xcworkspace`, not `Pock.xcodeproj`):

```sh
pod install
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

See [RELEASES.md](RELEASES.md) for `.pkg` packaging instructions and [CHANGELOG.md](CHANGELOG.md) for release notes.

---

## Privacy & Identity

- **Zero Telemetry**: No analytics, crash reporters, or paid services are bundled.
- **Preserved Compatibility**: Keeps the existing bundle identifier (`io.github.kalech7.pock-community`) and Preferences domain so existing widget layouts and macOS permissions carry over cleanly.

---

## License & Attribution

Licensed under the **MIT License** — see [LICENSE.md](LICENSE.md).

- Upstream fork: **Pock Community** (`kalech7/pock-community`)
- Original project: **Pock** (`pock.app`, Copyright (c) 2017 Pierluigi Galdi)
