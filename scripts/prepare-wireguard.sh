#!/bin/bash
# Fetch wireguard-apple (MIT) for the miPhone vpn variant and make its Package.swift
# acceptable to current SwiftPM. Output: MiPhoneTunnel/wireguard-apple (gitignored).
set -euo pipefail
TAG=${WIREGUARD_APPLE_TAG:-1.0.16-27}
DEST="$(cd "$(dirname "$0")/.." && pwd)/MiPhoneTunnel/wireguard-apple"
rm -rf "$DEST"
git clone --quiet --depth 1 --branch "$TAG" https://git.zx2c4.com/wireguard-apple "$DEST"
sed -i.bak -e 's/swift-tools-version:5.3/swift-tools-version:5.9/' \
  -e 's/\.macOS(\.v12)/.macOS("13.0")/' -e 's/\.iOS(\.v15)/.iOS("15.0")/' "$DEST/Package.swift"
rm "$DEST/Package.swift.bak"
grep -n -A3 "platforms" "$DEST/Package.swift"
