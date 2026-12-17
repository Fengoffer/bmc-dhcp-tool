#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TARGET_TRIPLE="${TARGET_TRIPLE:-$(rustc -vV | awk '/host:/ { print $2 }')}"
HOST_TRIPLE="$(rustc -vV | awk '/host:/ { print $2 }')"
ARCH="${DEB_ARCH:-amd64}"
VERSION="$(grep -m1 '^version = ' "$ROOT_DIR/crates/bmc-dhcp-cli/Cargo.toml" | sed 's/version = "\(.*\)"/\1/')"
DIST_DIR="$ROOT_DIR/dist"
BUILD_DIR="$DIST_DIR/deb/bmc-dhcp_${VERSION}_${ARCH}"
BINARY_PATH="${BINARY_PATH:-$ROOT_DIR/target/$TARGET_TRIPLE/release/bmc-dhcp}"

build_release_target() {
  if [ "$TARGET_TRIPLE" != "$HOST_TRIPLE" ] && command -v cargo-zigbuild >/dev/null 2>&1; then
    cargo zigbuild --release -p bmc-dhcp-cli --target "$TARGET_TRIPLE"
  else
    cargo build --release -p bmc-dhcp-cli --target "$TARGET_TRIPLE"
  fi
}

cd "$ROOT_DIR"
if [ ! -x "$BINARY_PATH" ]; then
  build_release_target
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/DEBIAN"
mkdir -p "$BUILD_DIR/usr/bin"
mkdir -p "$BUILD_DIR/usr/share/doc/bmc-dhcp"
mkdir -p "$BUILD_DIR/usr/share/bmc-dhcp/scripts"

cp "$BINARY_PATH" "$BUILD_DIR/usr/bin/bmc-dhcp"
chmod 0755 "$BUILD_DIR/usr/bin/bmc-dhcp"
cp "$ROOT_DIR/README.md" "$BUILD_DIR/usr/share/doc/bmc-dhcp/README.md"
cp "$ROOT_DIR/docs/platform-support.md" "$BUILD_DIR/usr/share/doc/bmc-dhcp/platform-support.md"
cp "$ROOT_DIR/docs/hardware-validation.md" "$BUILD_DIR/usr/share/doc/bmc-dhcp/hardware-validation.md"
cp "$ROOT_DIR/packaging/linux/README.md" "$BUILD_DIR/usr/share/doc/bmc-dhcp/linux-packaging.md"
cp "$ROOT_DIR/scripts/validate-linux-host.sh" "$BUILD_DIR/usr/share/bmc-dhcp/scripts/"

cat >"$BUILD_DIR/DEBIAN/control" <<EOF
Package: bmc-dhcp
Version: $VERSION
Section: net
Priority: optional
Architecture: $ARCH
Maintainer: PortDesk <support@example.invalid>
Description: BMC maintenance DHCP helper CLI
 Provides temporary DHCP service and diagnostics for isolated BMC maintenance links.
EOF

if command -v dpkg-deb >/dev/null 2>&1; then
  dpkg-deb --build --root-owner-group "$BUILD_DIR" "$DIST_DIR/bmc-dhcp_${VERSION}_${ARCH}.deb"
else
  STAGING="$DIST_DIR/deb/staging"
  rm -rf "$STAGING"
  mkdir -p "$STAGING"
  printf '2.0\n' >"$STAGING/debian-binary"
  tar -C "$BUILD_DIR/DEBIAN" --owner=0 --group=0 -czf "$STAGING/control.tar.gz" .
  tar -C "$BUILD_DIR" --exclude='./DEBIAN' --owner=0 --group=0 -czf "$STAGING/data.tar.gz" .
  (
    cd "$STAGING"
    ar -qS "$DIST_DIR/bmc-dhcp_${VERSION}_${ARCH}.deb" debian-binary control.tar.gz data.tar.gz
  )
fi

echo "Created $DIST_DIR/bmc-dhcp_${VERSION}_${ARCH}.deb"
