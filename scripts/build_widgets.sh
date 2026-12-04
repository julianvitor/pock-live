#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WIDGETS_SRC="$REPO_ROOT/CustomWidgets"
DEST_DIR="${POCK_WIDGETS_DIR:-$HOME/Library/Application Support/Pock/Widgets}"
SDK_PATH="$(DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun --sdk macosx --show-sdk-path)"
SWIFTC="$(DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun --find swiftc)"

POCKKIT_FRAMEWORK_DIR="${POCKKIT_FRAMEWORK_DIR:-}"
if [[ -z "$POCKKIT_FRAMEWORK_DIR" ]]; then
	CANDIDATE="$(find "$HOME/Library/Developer/Xcode/DerivedData" "$HOME/.gemini/antigravity/brain" -type d -path "*/Build/Products/Release/PockKit/PockKit.framework" 2>/dev/null | head -n 1 || true)"
	if [[ -n "$CANDIDATE" && -d "$CANDIDATE/Modules/PockKit.swiftmodule" ]]; then
		POCKKIT_FRAMEWORK_DIR="$(dirname "$CANDIDATE")"
	elif [[ -d "$REPO_ROOT/Pods/Pods.xcodeproj" ]]; then
		TMP_POCKKIT="$REPO_ROOT/.build-pockkit"
		DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project "$REPO_ROOT/Pods/Pods.xcodeproj" -scheme PockKit -configuration Release -derivedDataPath "$TMP_POCKKIT" build CODE_SIGNING_ALLOWED=NO MACOSX_DEPLOYMENT_TARGET=12.0 >/dev/null
		POCKKIT_FRAMEWORK_DIR="$TMP_POCKKIT/Build/Products/Release/PockKit"
	else
		echo "Error: PockKit.framework with swiftmodule not found. Set POCKKIT_FRAMEWORK_DIR." >&2
		exit 1
	fi
fi

mkdir -p "$DEST_DIR"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

build_widget() {
	local name="$1"
	local src_dir="$WIDGETS_SRC/$name"
	local swift_file="$src_dir/${name}Widget.swift"
	local plist_file="$src_dir/Info.plist"
	local bundle_dir="$DEST_DIR/${name}.pock"
	local tmp_bundle="$WORK_DIR/${name}.pock"

	mkdir -p "$tmp_bundle/Contents/MacOS"
	cp "$plist_file" "$tmp_bundle/Contents/Info.plist"
	plutil -lint "$tmp_bundle/Contents/Info.plist" >/dev/null

	local arm_bin="$WORK_DIR/${name}-arm64"
	local x86_bin="$WORK_DIR/${name}-x86_64"

	"$SWIFTC" -O \
		-sdk "$SDK_PATH" \
		-target arm64-apple-macosx12.0 \
		-F "$POCKKIT_FRAMEWORK_DIR" \
		-framework PockKit \
		-emit-library \
		-module-name "$name" \
		-Xlinker -bundle \
		-Xlinker -rpath -Xlinker @executable_path/../Frameworks \
		-o "$arm_bin" \
		"$swift_file"

	"$SWIFTC" -O \
		-sdk "$SDK_PATH" \
		-target x86_64-apple-macosx12.0 \
		-F "$POCKKIT_FRAMEWORK_DIR" \
		-framework PockKit \
		-emit-library \
		-module-name "$name" \
		-Xlinker -bundle \
		-Xlinker -rpath -Xlinker @executable_path/../Frameworks \
		-o "$x86_bin" \
		"$swift_file"

	lipo -create "$arm_bin" "$x86_bin" -output "$tmp_bundle/Contents/MacOS/$name"
	codesign --force --deep --sign - "$tmp_bundle"
	codesign --verify --deep --strict "$tmp_bundle"

	rm -rf "$bundle_dir"
	ditto "$tmp_bundle" "$bundle_dir"
	echo "Built and installed: $bundle_dir"
}

for widget in Pomodoro GitBranch EqualizerMusic SystemMonitor; do
	build_widget "$widget"
done
