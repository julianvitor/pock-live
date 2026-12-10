# pock-live 0.10.1-22

`pock-live` is an unofficial macOS Touch Bar fork under the [MIT License](LICENSE.md), derived from **Pock Community** and the original **Pock** (`pock.app`).

## Highlights

- **Charging Power & Voltage (`SystemMonitorPanel`)**: Displays negotiated USB-C/MagSafe charger wattage (`W`) and voltage (`V`) alongside live battery charge wattage (`+W`) and pack voltage (`V`) via `IOPSCopyExternalPowerAdapterDetails` and `AppleSmartBattery`.

## Installation

1. Download and open `pock-live.pkg` to install `Pock.app` into `/Applications` (or build from source via `SKIP_LOCAL_SIGNING=1 ./scripts/install_app.sh`).
2. *(Optional)* Build and install the custom `.pock` widgets with `./scripts/build_widgets.sh`.
3. Open **pock-live** (`Pock.app` in `/Applications`) and grant **Accessibility** permission in **System Settings > Privacy & Security > Accessibility** if prompted.

## Attribution

Original MIT license, copyright notices, and attribution to **Pock Community** and **Pock** (`pock.app`) are preserved in `LICENSE.md`.
