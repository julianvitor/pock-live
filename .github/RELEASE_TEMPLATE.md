# pock-live 0.10.1-21

`pock-live` is an unofficial macOS Touch Bar fork under the [MIT License](LICENSE.md), derived from **Pock Community** and the original **Pock** (`pock.app`).

## Highlights

- **Expanded System Monitor (`GPU` + `Battery`)**: Added **GPU** utilization/VRAM (`IOAccelerator`) and **Battery % + remaining time** (`IOKit.ps`) to `SystemMonitorPanel`, plus `30s` background disk-space caching.
- **Lower CPU & Battery Usage**: Event-driven Touch Bar power monitoring, automatic pause of widget timers when the Touch Bar backlight dims, adaptive `TouchBarOnekoView` scheduling, hidden faded overlays, and `.git` mtime/HEAD caching in `GitBranchWidget` (zero idle `/usr/bin/git` spawns).
- **Pomodoro & Git Fixes**: Wall-clock `PomodoroEngine` persistence across idle glow/Touch Bar rebuilds, active-repo tracking via `.git/HEAD` and `.git/index`, and removed `~/Documents` background polling.

## Installation

1. Download and open `pock-live.pkg` to install `Pock.app` into `/Applications` (or build from source via `SKIP_LOCAL_SIGNING=1 ./scripts/install_app.sh`).
2. *(Optional)* Build and install the custom `.pock` widgets with `./scripts/build_widgets.sh`.
3. Open **pock-live** (`Pock.app` in `/Applications`) and grant **Accessibility** permission in **System Settings > Privacy & Security > Accessibility** if prompted.

## Attribution

Original MIT license, copyright notices, and attribution to **Pock Community** and **Pock** (`pock.app`) are preserved in `LICENSE.md`.
