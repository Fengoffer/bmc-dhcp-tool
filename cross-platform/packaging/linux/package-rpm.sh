#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TARGET_TRIPLE="${TARGET_TRIPLE:-$(rustc -vV | awk '/host:/ { print $2 }')}"
HOST_TRIPLE="$(rustc -vV | awk '/host:/ { print $2 }')"
RPM_ARCH="${RPM_ARCH:-x86_64}"
VERSION="$(grep -m1 '^version = ' "$ROOT_DIR/crates/bmc-dhcp-cli/Cargo.toml" | sed 's/version = "\(.*\)"/\1/')"
DIST_DIR="$ROOT_DIR/dist"
BINARY_PATH="${BINARY_PATH:-$ROOT_DIR/target/$TARGET_TRIPLE/release/bmc-dhcp}"
RPM_METADATA="$(mktemp "${TMPDIR:-/tmp}/bmc-dhcp-rpm.XXXXXX.toml")"

cleanup() {
  rm -f "$RPM_METADATA"
}
trap cleanup EXIT

build_release_target() {
  if [ "$TARGET_TRIPLE" != "$HOST_TRIPLE" ] && command -v cargo-zigbuild >/dev/null 2>&1; then
    cargo zigbuild --release -p bmc-dhcp-cli --target "$TARGET_TRIPLE"
  else
    cargo build --release -p bmc-dhcp-cli --target "$TARGET_TRIPLE"
  fi
}

cd "$ROOT_DIR"
if ! command -v cargo-generate-rpm >/dev/null 2>&1; then
  echo "cargo-generate-rpm is required. Install it with: cargo install cargo-generate-rpm" >&2
  exit 1
fi

if [ ! -x "$BINARY_PATH" ]; then
  build_release_target
fi

cat >"$RPM_METADATA" <<EOF
name = "bmc-dhcp"
version = "$VERSION"
release = "1"
license = "Proprietary"
summary = "BMC maintenance DHCP helper CLI"
auto-req = "disabled"
require-sh = false
assets = [
  { source = "$BINARY_PATH", dest = "/usr/bin/bmc-dhcp", mode = "755" },
  { source = "README.md", dest = "/usr/share/doc/bmc-dhcp/README.md", mode = "644", doc = true },
  { source = "docs/platform-support.md", dest = "/usr/share/doc/bmc-dhcp/platform-support.md", mode = "644", doc = true },
  { source = "docs/hardware-validation.md", dest = "/usr/share/doc/bmc-dhcp/hardware-validation.md", mode = "644", doc = true },
  { source = "packaging/linux/README.md", dest = "/usr/share/doc/bmc-dhcp/linux-packaging.md", mode = "644", doc = true },
  { source = "scripts/validate-linux-host.sh", dest = "/usr/share/bmc-dhcp/scripts/validate-linux-host.sh", mode = "755" }
]
EOF

mkdir -p "$DIST_DIR"
rm -f "$DIST_DIR"/bmc-dhcp-"$VERSION"-1."$RPM_ARCH".rpm
cargo generate-rpm \
  -p crates/bmc-dhcp-cli \
  --arch "$RPM_ARCH" \
  --target "$TARGET_TRIPLE" \
  --metadata-overwrite "$RPM_METADATA" \
  --auto-req disabled \
  --payload-compress gzip \
  --output "$DIST_DIR/bmc-dhcp-$VERSION-1.$RPM_ARCH.rpm"

echo "Created $DIST_DIR/bmc-dhcp-$VERSION-1.$RPM_ARCH.rpm"
