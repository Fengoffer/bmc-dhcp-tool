#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BINARY="${BMC_DHCP_BIN:-$ROOT_DIR/target/release/bmc-dhcp}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/dist/validation-linux}"
INTERFACE="${INTERFACE:-}"
SERVER_IP="${SERVER_IP:-192.168.8.1}"
SUBNET_MASK="${SUBNET_MASK:-255.255.255.0}"
POOL_START="${POOL_START:-192.168.8.50}"
POOL_END="${POOL_END:-192.168.8.254}"
RUN_REAL="${RUN_REAL:-0}"

usage() {
  cat <<'USAGE'
Usage:
  scripts/validate-linux-host.sh

Environment:
  BMC_DHCP_BIN  Path to bmc-dhcp. Defaults to target/release/bmc-dhcp.
  OUTPUT_DIR    Validation output directory. Defaults to dist/validation-linux.
  INTERFACE     Interface ID to use for dry-run and optional real serve.
  SERVER_IP     Static IPv4 configured on INTERFACE. Defaults to 192.168.8.1.
  SUBNET_MASK   Subnet mask. Defaults to 255.255.255.0.
  POOL_START    Pool start. Defaults to 192.168.8.50.
  POOL_END      Pool end. Defaults to 192.168.8.254.
  RUN_REAL=1    Start real DHCP serve after safe checks. Use only on isolated BMC links.
USAGE
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  usage
  exit 0
fi

cd "$ROOT_DIR"
if [ ! -x "$BINARY" ]; then
  cargo build --release -p bmc-dhcp-cli
fi

mkdir -p "$OUTPUT_DIR"

"$BINARY" --version >"$OUTPUT_DIR/version.txt"
"$BINARY" --list-interfaces --json >"$OUTPUT_DIR/interfaces.json"

if [ -z "$INTERFACE" ]; then
  if ! command -v python3 >/dev/null 2>&1; then
    echo "Set INTERFACE explicitly or install python3 to auto-select the first active adapter." >&2
    echo "Interface list was written to $OUTPUT_DIR/interfaces.json." >&2
    exit 3
  fi
  INTERFACE="$("$BINARY" --list-interfaces --json | python3 -c '
import json, sys
data = json.load(sys.stdin)
for item in data.get("interfaces", []):
    if item.get("is_active") and not item.get("is_loopback"):
        print(item.get("id", ""))
        break
' || true)"
fi

if [ -z "$INTERFACE" ]; then
  echo "No active non-loopback IPv4 interface found; wrote $OUTPUT_DIR/interfaces.json." >&2
  exit 3
fi

"$BINARY" serve \
  --interface "$INTERFACE" \
  --server-ip "$SERVER_IP" \
  --subnet-mask "$SUBNET_MASK" \
  --pool-start "$POOL_START" \
  --pool-end "$POOL_END" \
  --dry-run \
  --json >"$OUTPUT_DIR/dry-run.json"

"$BINARY" diagnose --interface "$INTERFACE" --output "$OUTPUT_DIR/diagnose.md"

set +e
"$BINARY" serve \
  --interface definitely-not-a-real-interface \
  --server-ip "$SERVER_IP" \
  --subnet-mask "$SUBNET_MASK" \
  --pool-start "$POOL_START" \
  --pool-end "$POOL_END" \
  >"$OUTPUT_DIR/missing-interface.out" \
  2>"$OUTPUT_DIR/missing-interface.err"
missing_rc=$?
set -e

if [ "$missing_rc" -eq 0 ]; then
  echo "Expected missing interface preflight to fail." >&2
  exit 4
fi
grep -q "interface_not_found" "$OUTPUT_DIR/missing-interface.err"

if [ "$RUN_REAL" = "1" ]; then
  echo "Starting real DHCP serve. Confirm this host is connected only to an isolated BMC maintenance link."
  "$BINARY" serve \
    --interface "$INTERFACE" \
    --server-ip "$SERVER_IP" \
    --subnet-mask "$SUBNET_MASK" \
    --pool-start "$POOL_START" \
    --pool-end "$POOL_END"
else
  BINARY_VERSION="$(cat "$OUTPUT_DIR/version.txt")"
  GENERATED_AT="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  OS_NAME="$(uname -s)"
  OS_RELEASE="$(uname -r)"
  ARCH="$(uname -m)"
  cat >"$OUTPUT_DIR/manifest.json" <<EOF
{
  "tool": "bmc-dhcp",
  "version": "$BINARY_VERSION",
  "generated_at": "$GENERATED_AT",
  "platform": {
    "os": "$OS_NAME",
    "release": "$OS_RELEASE",
    "arch": "$ARCH"
  },
  "config": {
    "interface": "$INTERFACE",
    "server_ip": "$SERVER_IP",
    "subnet_mask": "$SUBNET_MASK",
    "pool_start": "$POOL_START",
    "pool_end": "$POOL_END",
    "run_real": "$RUN_REAL"
  },
  "outputs": [
    "version.txt",
    "interfaces.json",
    "dry-run.json",
    "diagnose.md",
    "missing-interface.out",
    "missing-interface.err",
    "validation-summary.md"
  ]
}
EOF
  cat >"$OUTPUT_DIR/validation-summary.md" <<EOF
# bmc-dhcp Linux Validation Summary

- Generated: $GENERATED_AT
- Platform: $OS_NAME $OS_RELEASE $ARCH
- Binary: $BINARY
- Version: $BINARY_VERSION
- Interface: $INTERFACE
- Server IP: $SERVER_IP
- Pool: $POOL_START - $POOL_END
- Real DHCP started: no

## Checks

- Version command: passed
- Interface listing: passed
- Dry-run config validation: passed
- Diagnose report: passed
- Missing-interface preflight: passed with interface_not_found

Real DHCP was not started. Set RUN_REAL=1 only on an isolated BMC maintenance link.
EOF
  tar -C "$OUTPUT_DIR" -czf "$OUTPUT_DIR/support-bundle.tar.gz" \
    version.txt \
    interfaces.json \
    dry-run.json \
    diagnose.md \
    missing-interface.out \
    missing-interface.err \
    manifest.json \
    validation-summary.md
  echo "Safe Linux validation complete. Real DHCP serve was not started. Outputs: $OUTPUT_DIR"
  echo "Support bundle: $OUTPUT_DIR/support-bundle.tar.gz"
fi
