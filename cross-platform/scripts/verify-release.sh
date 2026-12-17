#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "== Rust formatting =="
cargo fmt --check

echo "== Rust tests =="
cargo test

echo "== CLI interface listing =="
cargo run -p bmc-dhcp-cli -- --list-interfaces --json >/tmp/bmc-dhcp-interfaces.json

echo "== CLI dry-run JSON =="
cargo run -p bmc-dhcp-cli -- serve --interface eth0 --server-ip 192.168.8.1 --subnet-mask 255.255.255.0 --pool-start 192.168.8.50 --pool-end 192.168.8.254 --dry-run --json >/tmp/bmc-dhcp-dry-run.json

echo "== Missing interface preflight =="
set +e
cargo run -p bmc-dhcp-cli -- serve \
  --interface definitely-not-a-real-interface \
  --server-ip 192.168.8.1 \
  --subnet-mask 255.255.255.0 \
  --pool-start 192.168.8.50 \
  --pool-end 192.168.8.254 \
  >/tmp/bmc-dhcp-missing-interface.out \
  2>/tmp/bmc-dhcp-missing-interface.err
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  echo "Expected missing interface command to fail" >&2
  exit 1
fi
grep -q "interface_not_found" /tmp/bmc-dhcp-missing-interface.err

echo "== Packaging script syntax =="
bash -n packaging/linux/package-tarball.sh
bash -n packaging/linux/package-deb.sh
bash -n packaging/linux/package-rpm.sh
bash -n packaging/windows/package-zip.sh
bash -n scripts/validate-linux-host.sh
grep -q "support-bundle.tar.gz" scripts/validate-linux-host.sh
grep -q "support-bundle.zip" scripts/Validate-WindowsHost.ps1
scripts/package-release-matrix.sh --check
scripts/package-release-matrix.sh --check-targets >/tmp/bmc-dhcp-release-targets.txt
test -f scripts/Validate-WindowsHost.ps1

echo "Release verification passed."
