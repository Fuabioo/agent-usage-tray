#!/usr/bin/env bash
# Assemble "Agent Usage.app": the Swift menu bar app and the Rust `agent-usage` CLI side by side in
# Contents/MacOS, built from one tree, stamped with the Cargo.toml version and ad-hoc signed.
#
# Usage: macos/build-app.sh [--debug] [OUTPUT_DIR]
#   --debug      build unoptimized (faster); default is release
#   OUTPUT_DIR   where to write the .app (default: macos/build)
#
# Environment:
#   CARGO_TARGET_DIR    cargo's build directory (default: target)
#   SWIFT_SCRATCH_DIR   SwiftPM's build directory (default: macos/AgentUsageMenuBar/.build)
#   SDKROOT             macOS SDK to build the app against (default: picked below)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PKG="$ROOT/macos/AgentUsageMenuBar"

CONFIG="release"
OUT="$ROOT/macos/build"

for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG="debug" ;;
    -*) echo "build-app: unknown option: $arg" >&2; exit 2 ;;
    *) OUT="$arg" ;;
  esac
done

VERSION="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$ROOT/Cargo.toml" | head -1)"
[ -n "$VERSION" ] || { echo "build-app: no version in Cargo.toml" >&2; exit 1; }

# The CLI prints this commit in --version. A build with local changes is marked, so it can never
# pass for the commit it started from.
AGENT_USAGE_COMMIT="$(git -C "$ROOT" describe --always --abbrev=7 --dirty --exclude '*')"
export AGENT_USAGE_COMMIT

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
SCRATCH="${SWIFT_SCRATCH_DIR:-$PKG/.build}"

echo "==> Building agent-usage CLI $VERSION at $AGENT_USAGE_COMMIT ($CONFIG)"
PROFILE="$CONFIG"
[ "$CONFIG" = "debug" ] && PROFILE="dev"
cargo build --manifest-path "$ROOT/Cargo.toml" --profile "$PROFILE" -p agent-usage-cli
CLI="$CARGO_TARGET_DIR/$CONFIG/agent-usage"

# The macOS 27 SDK turns SwiftUI's `@State` into a macro whose compiler plugin (SwiftUIMacros)
# Command Line Tools does not ship, so a CLT-only machine can't compile against it. When the plugin
# is missing and no SDKROOT was chosen, build against the newest installed pre-27 SDK instead.
pick_sdk() {
  local plugins
  plugins="$(dirname "$(xcrun -f swift)")/../lib/swift/host/plugins"
  [ -e "$plugins/libSwiftUIMacros.dylib" ] && return
  ls -d "$(xcode-select -p)"/SDKs/MacOSX2[0-6]*.sdk 2>/dev/null | sort -V | tail -1
}

if [ -z "${SDKROOT:-}" ]; then
  FALLBACK_SDK="$(pick_sdk || true)"
  if [ -n "$FALLBACK_SDK" ]; then
    export SDKROOT="$FALLBACK_SDK"
    echo "==> SwiftUIMacros plugin missing; building against $(basename "$SDKROOT")"
  fi
fi

echo "==> Building the menu bar app ($CONFIG)"
SWIFT_ARGS=(-c "$CONFIG" --package-path "$PKG" --scratch-path "$SCRATCH")
swift build "${SWIFT_ARGS[@]}"
APP_BIN="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)/AgentUsageMenuBar"

APP="$OUT/Agent Usage.app"
MACOS="$APP/Contents/MacOS"
RESOURCES="$APP/Contents/Resources"
PLIST="$APP/Contents/Info.plist"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"
cp "$APP_BIN" "$MACOS/Agent Usage"
cp "$CLI" "$MACOS/agent-usage"
cp "$PKG/Resources/Info.plist" "$PLIST"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST"
plutil -replace CFBundleVersion -string "$VERSION" "$PLIST"

# Per-agent logos as vector PDFs (regenerate from the SVGs with macos/render-logos.sh when a logo
# changes). The app loads <agent-id>.pdf from Resources and tints it.
cp "$PKG/Resources/agents"/*.pdf "$RESOURCES/"

# Debug symbols name every object file by its absolute path on the build machine.
if [ "$CONFIG" = "release" ]; then
  strip -S "$MACOS/Agent Usage" "$MACOS/agent-usage"
fi

# Inside out: sealing the bundle records the CLI's signature, so the CLI is signed first.
echo "==> Ad-hoc signing"
codesign --force --sign - --identifier dev.fuabioo.agent-usage "$MACOS/agent-usage"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Done: $APP"
echo "    Launch with: open \"$APP\"   (adds the menu bar item)"
