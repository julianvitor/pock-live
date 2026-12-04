# Changelog

All notable changes to **pock-live** are documented here.

`pock-live` is an unofficial fork under the [MIT License](LICENSE.md), derived from **Pock Community**, which comes from **Pock** (`pock.app`).

## 0.10.1-20 (pock-live)

- **Fork Identity & Privacy**: Rebranded app display name and documentation to **pock-live** while preserving MIT License attribution, bundle identifier compatibility, and zero telemetry/analytics.
- **Notification Edge Glow**: Lights up the Touch Bar perimeter on incoming macOS notifications with configurable **Solid color** (color picker) or animated **Rainbow** mode and adjustable duration in Preferences.
- **Idle Touch Bar Effect**: Added ambient Touch Bar effect after configurable inactivity.
- **Oneko Touch Bar Cat**: Added toggleable bottom-edge `10x10` Oneko cat that walks across the Touch Bar and pauses in gaps between icons/Dock items to avoid covering labels.
- **Custom `.pock` Widgets (`CustomWidgets/`) + Universal Builder (`scripts/build_widgets.sh`)**:
  - **Pomodoro**: Compact focus/break timer pill (`25m` / `5m` / `15m`) with tap controls.
  - **Git Branch**: Current repo branch & dirty indicator with tap-to-peek up to 3 recent branches.
  - **Equalizer Music**: Reactive equalizer bars synced to Apple Music, Spotify, and active system audio playback with Now Playing metadata and media controls.
  - **System Monitor**: Compact `78 pt` Touch Bar pill (thermal indicator, live CPU sparkline, CPU/RAM %) that opens an expanded Touch Bar `SystemMonitorPanel` (CPU load, RAM, Network ↓/↑, SSD free space, thermal/uptime status, Activity Monitor button, and right-side Close button).
- **Widget & Control Fixes**:
  - Fixed returning from Pock (`fullControlStrip`) back to macOS native Control Strip without instant override.
  - Added working native `CoreAudio` volume/mute and `DisplayServices` brightness controls for `ControlCentre.pock`.
  - Compacted **Weather** badge width (`76 pt`), updated **Audio Output** icon (`cable.connector`), and added **Status** tap actions (Wi-Fi toggle, Battery -> Activity Monitor) plus `NSFunctionRow` guard.
  - Added local rotating file logging to `~/Library/Logs/pock-live/pock-live.log`.
