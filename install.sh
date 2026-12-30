#!/bin/bash
# Installs the latest release of Localume, or updates it:
#   curl -fsSL https://raw.githubusercontent.com/ttankz/localume/main/install.sh | bash
# It downloads the source, builds it on this Mac and copies the app to ~/Applications. No admin password needed.
set -euo pipefail

REPO=ttankz/localume
fail() { echo "Localume: $*" >&2; exit 1; }

# Everything is in a function, so a download that stops halfway runs nothing
main() {
  [ "$(uname -s)" = Darwin ] || fail "this installer is for macOS. For Windows, see https://github.com/$REPO/blob/main/windows/README.md"
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "macOS 14 or later is needed."
  xcode-select -p >/dev/null 2>&1 || fail "Apple's command line tools are missing. Run 'xcode-select --install', then try again."

  local tag
  tag=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" | sed -nE 's/.*"tag_name": *"(v[0-9]+(\.[0-9]+)*)".*/\1/p' | head -1) || true
  [ -n "$tag" ] || fail "couldn't reach GitHub to find the latest version. Try again in a few minutes."

  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  echo "Downloading Localume ${tag#v}…"
  curl -fsSL "https://github.com/$REPO/archive/refs/tags/$tag.tar.gz" | tar -xz -C "$work" --strip-components 1 || fail "the download failed. Try again."
  echo "Building… this takes about a minute"
  (cd "$work" && LOCALUME_REPO=$REPO LOCALUME_VERSION=${tag#v} bash build.sh install) >"$work/log" 2>&1 || { tail -20 "$work/log" >&2; fail "the build failed. Please report it: https://github.com/$REPO/issues"; }
  echo "Done. Localume ${tag#v} is in your menu bar."
}
main
