#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

LINUX_TARGETS=(
  "x86_64-unknown-linux-gnu"
  "aarch64-unknown-linux-gnu"
  "loongarch64-unknown-linux-gnu"
  "x86_64-unknown-linux-musl"
)

WINDOWS_TARGETS=(
  "x86_64-pc-windows-msvc"
  "aarch64-pc-windows-msvc"
  "x86_64-pc-windows-gnu"
)

usage() {
  cat <<'USAGE'
Usage:
  scripts/package-release-matrix.sh --list-targets
  scripts/package-release-matrix.sh --check
  scripts/package-release-matrix.sh --check-targets
  scripts/package-release-matrix.sh --build

Options:
  --list-targets  Print the release target matrix.
  --check         Validate script syntax and required files without building.
  --check-targets Print Rust target status and likely host linker needs.
  --build         Build and package every target installed in the local toolchain.
USAGE
}

list_targets() {
  printf '%s\n' "${LINUX_TARGETS[@]}" "${WINDOWS_TARGETS[@]}"
}

check_scripts() {
  cd "$ROOT_DIR"
  bash -n packaging/linux/package-tarball.sh
  bash -n packaging/linux/package-deb.sh
  bash -n packaging/linux/package-rpm.sh
  bash -n packaging/windows/package-zip.sh
  bash -n scripts/package-release-matrix.sh
  bash -n scripts/validate-linux-host.sh
  test -f README.md
  test -f docs/platform-support.md
  test -f docs/hardware-validation.md
  test -f scripts/Validate-WindowsHost.ps1
  list_targets >/dev/null
}

check_targets() {
  local installed_targets
  installed_targets="$(rustup target list --installed)"
  for target in "${LINUX_TARGETS[@]}" "${WINDOWS_TARGETS[@]}"; do
    if printf '%s\n' "$installed_targets" | grep -qx "$target"; then
      printf '%s installed %s\n' "$target" "$(target_toolchain_note "$target")"
    else
      printf '%s missing %s\n' "$target" "$(target_toolchain_note "$target")"
    fi
  done
}

target_toolchain_note() {
  case "$1" in
    x86_64-unknown-linux-gnu)
      printf 'needs Linux GNU linker when cross-building'
      ;;
    aarch64-unknown-linux-gnu)
      printf 'needs aarch64 Linux GNU linker when cross-building'
      ;;
    loongarch64-unknown-linux-gnu)
      printf 'needs LoongArch Linux GNU linker when cross-building'
      ;;
    x86_64-unknown-linux-musl)
      printf 'needs musl target and linker when cross-building'
      ;;
    x86_64-pc-windows-gnu)
      printf 'needs mingw-w64 dlltool/linker when cross-building'
      ;;
    x86_64-pc-windows-msvc | aarch64-pc-windows-msvc)
      printf 'best built on Windows with MSVC build tools'
      ;;
    *)
      printf 'check platform linker requirements'
      ;;
  esac
}

build_matrix() {
  cd "$ROOT_DIR"
  for target in "${LINUX_TARGETS[@]}"; do
    if rustup target list --installed | grep -qx "$target"; then
      TARGET_TRIPLE="$target" packaging/linux/package-tarball.sh
    else
      echo "Skipping $target: Rust target is not installed." >&2
    fi
  done

  for target in "${WINDOWS_TARGETS[@]}"; do
    if rustup target list --installed | grep -qx "$target"; then
      TARGET_TRIPLE="$target" packaging/windows/package-zip.sh
    else
      echo "Skipping $target: Rust target is not installed." >&2
    fi
  done
}

case "${1:-}" in
  --list-targets)
    list_targets
    ;;
  --check)
    check_scripts
    ;;
  --check-targets)
    check_targets
    ;;
  --build)
    build_matrix
    ;;
  -h | --help)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
