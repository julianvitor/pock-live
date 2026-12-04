# pock-live 0.10.1-20

`pock-live` is an unofficial macOS Touch Bar fork under the [MIT License](LICENSE.md), derived from **Pock Community** and the original **Pock** (`pock.app`).

## Highlights

- **Notification Edge Glow**: Touch Bar perimeter glow on incoming macOS notifications with **Solid color** and animated **Rainbow** modes in Preferences.
- **Idle Touch Bar Effect & Bottom-Edge Oneko Cat**: Ambient Touch Bar idle overlay plus a `10x10` Oneko cat walking along the bottom edge and resting between icons.
- **4 Custom `.pock` Widgets** (`./scripts/build_widgets.sh`): **Pomodoro**, **GitBranch** (with tap-to-peek recent branches), **EqualizerMusic**, and compact **SystemMonitor** (`78 pt`) with an expanded full-bar `SystemMonitorPanel`.
- **Control Centre & Widget Refinements**: Working native `CoreAudio` volume/mute and `DisplayServices` brightness controls for `ControlCentre.pock`, compact **Weather** (`76 pt`), `cable.connector` **Audio Output** icon, **Status** tap actions, reliable return to native Control Strip, and local rotating logs in `~/Library/Logs/pock-live/pock-live.log`.

## Installation

1. Download and open `pock-live.pkg` to install `Pock.app` into `/Applications` (or build from source via `./scripts/install_app.sh`).
2. *(Optional)* Build and install the custom `.pock` widgets with `./scripts/build_widgets.sh`.
3. Open **pock-live** (`Pock.app` in `/Applications`) and grant **Accessibility** permission in **System Settings > Privacy & Security > Accessibility** if prompted.

## Attribution

Original MIT license, copyright notices, and attribution to **Pock Community** and **Pock** (`pock.app`) are preserved in `LICENSE.md`.
