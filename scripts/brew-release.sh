#!/usr/bin/env bash
# Publishes "Agent Usage.app" (menu bar app plus the `agent-usage` CLI) to the public Homebrew tap.
# The zipped app is the one asset of a `vX.Y.Z` release on this repo, and Casks/agent-usage.rb on
# the tap points at it. Builds for Apple Silicon only.
#
#   scripts/brew-release.sh             publish. Needs a clean tree, HEAD on origin/main and a
#                                       Cargo.toml version that has no release yet
#   scripts/brew-release.sh --dry-run   build, package and prepare the tap change, then stop. Unmet
#                                       publishing conditions are listed instead of fatal. Leaves
#                                       the zip, the cask and the tap diff in macos/build/release
set -euo pipefail
TAP=Fuabioo/homebrew-tap
SRC=Fuabioo/agent-usage-tray
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO"

DRY_RUN=false
case "${1:-}" in
  "") ;;
  --dry-run) DRY_RUN=true ;;
  *) echo "usage: scripts/brew-release.sh [--dry-run]" >&2; exit 2 ;;
esac

die() {
  echo "brew-release: $1" >&2
  exit 1
}

# A condition for publishing: fatal, except in a dry run, which cannot publish.
refuse() {
  $DRY_RUN || die "$1"
  echo "brew-release: a real run would stop here: $1" >&2
}

[ "$(uname -sm)" = "Darwin arm64" ] || die "builds for Apple Silicon only"
[ -z "$(git status --porcelain)" ] || refuse "uncommitted changes"
REV=$(git rev-parse HEAD)
git fetch -q origin
git merge-base --is-ancestor "$REV" origin/main || refuse "HEAD is not on origin/main; push it first"
VER=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml | head -1)
[ -n "$VER" ] || die "no version in Cargo.toml"
TAG=v$VER
# Listing the tags keeps a failed lookup apart from an unused version.
USED_TAGS=$(gh release list --repo "$SRC" --limit 1000 --json tagName --jq '.[].tagName')
if grep -qxF "$TAG" <<< "$USED_TAGS"; then
  refuse "$TAG is already on $SRC; bump the version in Cargo.toml"
fi
# An existing tag would win over --target, and the release would point at another commit.
REMOTE_TAG=$(git ls-remote --tags origin "refs/tags/$TAG")
[ -z "$REMOTE_TAG" ] || refuse "the tag $TAG already exists on origin"
cargo metadata --locked --format-version 1 > /dev/null || die "Cargo.lock does not match Cargo.toml"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# The build is public: no home directory in its embedded source paths.
RUSTFLAGS="--remap-path-prefix=$HOME=~" CARGO_TARGET_DIR=$T/target SWIFT_SCRATCH_DIR=$T/swift \
  macos/build-app.sh "$T/app"
APP="$T/app/Agent Usage.app"
if grep -rqF "$HOME" "$APP"; then
  die "the app embeds $HOME"
fi

# Check what a user unpacks, not what went in.
ZIP=Agent-Usage-$VER-arm64.zip
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$T/$ZIP"
ditto -x -k "$T/$ZIP" "$T/unpacked"
UNPACKED="$T/unpacked/Agent Usage.app"
codesign --verify --deep --strict "$UNPACKED" || die "the unpacked app fails signature verification"
APP_VER=$(plutil -extract CFBundleShortVersionString raw "$UNPACKED/Contents/Info.plist")
[ "$APP_VER" = "$VER" ] || die "the app says version $APP_VER, Cargo.toml says $VER"
CLI_VER=$(HOME=$T XDG_CONFIG_HOME=$T/config XDG_CACHE_HOME=$T/cache \
  "$UNPACKED/Contents/MacOS/agent-usage" --version)
COMMIT=$(git rev-parse --short=7 HEAD)
[ "$CLI_VER" = "agent-usage $VER ($COMMIT)" ] ||
  refuse "the CLI says \"$CLI_VER\", expected \"agent-usage $VER ($COMMIT)\""
SHA=$(shasum -a 256 "$T/$ZIP" | cut -d' ' -f1)

gh repo clone "$TAP" "$T/tap" -- -q
mkdir -p "$T/tap/Casks"
cat > "$T/tap/Casks/agent-usage.rb" <<CASK
# Written by scripts/brew-release.sh in the agent-usage-tray repo; edit it there.
cask "agent-usage" do
  version "$VER"
  sha256 "$SHA"

  url "https://github.com/$SRC/releases/download/v#{version}/Agent-Usage-#{version}-arm64.zip"
  name "Agent Usage"
  desc "Usage and pace of AI coding agents: menu bar app and CLI"
  homepage "https://github.com/$SRC"

  depends_on arch: :arm64
  depends_on macos: :ventura

  app "Agent Usage.app"
  binary "#{appdir}/Agent Usage.app/Contents/MacOS/agent-usage"

  # The app is ad-hoc signed and not notarized, so macOS blocks it while it carries this flag.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/Agent Usage.app"]
  end

  uninstall quit: "dev.fuabioo.AgentUsageMenuBar"

  zap trash: [
    "~/.cache/agent-usage",
    "~/.config/agent-usage",
    "~/Library/Preferences/dev.fuabioo.AgentUsageMenuBar.plist",
  ]

  caveats <<~EOS
    Agent Usage is not notarized by Apple. This cask removes the macOS quarantine
    flag from the app it installs, and from nothing else.
  EOS
end
CASK

# The cask takes over the formula's name. Homebrew reads tap_migrations.json when a formula
# disappears from a tap, and moves an installed copy to the cask named there.
rm -f "$T/tap/Formula/agent-usage.rb"
python3 - "$T/tap" <<'PY'
import json
import pathlib
import re
import sys

tap = pathlib.Path(sys.argv[1])

migrations = tap / "tap_migrations.json"
entries = json.loads(migrations.read_text()) if migrations.exists() else {}
entries["agent-usage"] = "fuabioo/tap/agent-usage"
migrations.write_text(json.dumps(entries, indent=2, sort_keys=True) + "\n")

entry = """### agent-usage
Usage and pace of AI coding agents (Claude, Codex): a macOS menu bar app and the
`agent-usage` CLI in one install. Apple Silicon.

```bash
brew tap fuabioo/tap && brew trust --cask fuabioo/tap/agent-usage
brew install --cask fuabioo/tap/agent-usage
```

"""
readme = tap / "README.md"
text = readme.read_text()
section = re.compile(r"^### agent-usage\n.*?(?=^#{2,3} )", re.M | re.S)
if section.search(text):
    text = section.sub(lambda _: entry, text, count=1)
elif "## Development\n" in text:
    text = text.replace("## Development\n", entry + "## Development\n", 1)
else:
    sys.exit("brew-release: no place for the agent-usage entry in the tap README")
readme.write_text(text)
PY
git -C "$T/tap" add --all

if $DRY_RUN; then
  OUT=$REPO/macos/build/release
  rm -rf "$OUT"
  mkdir -p "$OUT"
  cp "$T/$ZIP" "$T/tap/Casks/agent-usage.rb" "$OUT/"
  git -C "$T/tap" diff --cached > "$OUT/tap.diff"
  git -C "$T/tap" diff --cached --stat
  echo "dry run: nothing published; see $OUT"
  exit 0
fi

# The release stays a draft until the tap is ready to be pushed, so a failure before that leaves
# nothing public. The cask is pushed last: its download has to exist first.
git -C "$T/tap" commit -q -m "agent-usage $VER"
git -C "$T/tap" push -q --dry-run
gh release create "$TAG" --draft --repo "$SRC" --target "$REV" --title "Agent Usage $VER" \
  --notes "Agent Usage $VER, menu bar app and CLI, built from commit $REV. Install: \`brew tap fuabioo/tap && brew trust --cask fuabioo/tap/agent-usage && brew install --cask fuabioo/tap/agent-usage\`." "$T/$ZIP"
gh release edit "$TAG" --repo "$SRC" --draft=false > /dev/null
git -C "$T/tap" push -q || die "$TAG is published but the tap is not updated. Delete the release and its tag, then run this again"
echo "published $TAG ($REV): brew install --cask fuabioo/tap/agent-usage"
