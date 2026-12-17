#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TARGET_TRIPLE="${TARGET_TRIPLE:-$(rustc -vV | awk '/host:/ { print $2 }')}"
HOST_TRIPLE="$(rustc -vV | awk '/host:/ { print $2 }')"
VERSION="$(grep -m1 '^version = ' "$ROOT_DIR/crates/bmc-dhcp-cli/Cargo.toml" | sed 's/version = "\(.*\)"/\1/')"
DIST_DIR="$ROOT_DIR/dist"
PACKAGE_DIR="$DIST_DIR/bmc-dhcp-$VERSION-$TARGET_TRIPLE"
BINARY_PATH="$ROOT_DIR/target/$TARGET_TRIPLE/release/bmc-dhcp.exe"
EXE_ARTIFACT="$DIST_DIR/bmc-dhcp-$VERSION-$TARGET_TRIPLE.exe"

build_release_target() {
  if [ "$TARGET_TRIPLE" != "$HOST_TRIPLE" ] && command -v cargo-zigbuild >/dev/null 2>&1; then
    cargo zigbuild --release -p bmc-dhcp-cli --target "$TARGET_TRIPLE"
  else
    cargo build --release -p bmc-dhcp-cli --target "$TARGET_TRIPLE"
  fi
}

cd "$ROOT_DIR"
build_release_target

rm -rf "$PACKAGE_DIR"
mkdir -p "$PACKAGE_DIR"
cp "$BINARY_PATH" "$PACKAGE_DIR/"
cp "$BINARY_PATH" "$EXE_ARTIFACT"
cp "$ROOT_DIR/README.md" "$PACKAGE_DIR/"
cp "$ROOT_DIR/docs/platform-support.md" "$PACKAGE_DIR/platform-support.md"
cp "$ROOT_DIR/docs/hardware-validation.md" "$PACKAGE_DIR/hardware-validation.md"
cp "$ROOT_DIR/packaging/windows/README.md" "$PACKAGE_DIR/windows-packaging.md"
mkdir -p "$PACKAGE_DIR/scripts"
cp "$ROOT_DIR/scripts/Validate-WindowsHost.ps1" "$PACKAGE_DIR/scripts/"

(
  cd "$DIST_DIR"
  rm -f "$(basename "$PACKAGE_DIR").zip"
  zip -qr "$(basename "$PACKAGE_DIR").zip" "$(basename "$PACKAGE_DIR")"
)
echo "Created $PACKAGE_DIR.zip"
echo "Created $EXE_ARTIFACT"
