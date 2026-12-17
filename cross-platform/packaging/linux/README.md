# Linux Packaging

## Tarball

The tarball script is the lowest-friction artifact and works across Debian, Ubuntu, Fedora, RHEL-family, openSUSE, Arch, openEuler, UOS, Kylin, Deepin, and Anolis after the binary is built for the target architecture.

```bash
cd cross-platform
./packaging/linux/package-tarball.sh
```

Build a specific target triple:

```bash
TARGET_TRIPLE=x86_64-unknown-linux-gnu ./packaging/linux/package-tarball.sh
TARGET_TRIPLE=aarch64-unknown-linux-gnu ./packaging/linux/package-tarball.sh
TARGET_TRIPLE=loongarch64-unknown-linux-gnu ./packaging/linux/package-tarball.sh
TARGET_TRIPLE=x86_64-unknown-linux-musl ./packaging/linux/package-tarball.sh
```

Or use the release matrix wrapper:

```bash
./scripts/package-release-matrix.sh --list-targets
./scripts/package-release-matrix.sh --check-targets
./scripts/package-release-matrix.sh --build
```

When cross-building from macOS, a Rust target being installed is not enough by itself: GNU Linux targets still need a matching Linux linker, and musl targets need musl linker support. Running the tarball script on the target Linux distribution is the simplest validation path.

Output:

```text
dist/bmc-dhcp-<version>-<target-triple>.tar.gz
```

## Host Validation

After extracting a tarball on Linux, run the safe validation script before starting real DHCP:

```bash
BMC_DHCP_BIN=./bmc-dhcp ./scripts/validate-linux-host.sh
```

Set `INTERFACE`, `SERVER_IP`, `POOL_START`, and `POOL_END` when validating a specific maintenance adapter:

```bash
INTERFACE=eth0 SERVER_IP=192.168.8.1 BMC_DHCP_BIN=./bmc-dhcp ./scripts/validate-linux-host.sh
```

The script writes version, interface list, dry-run, diagnostics, missing-interface preflight output, `manifest.json`, `validation-summary.md`, and `support-bundle.tar.gz` under `dist/validation-linux` by default. It starts real DHCP only when `RUN_REAL=1` is set.

## Permissions

Start with `sudo` during validation:

```bash
sudo ./bmc-dhcp serve --interface eth0 --server-ip 192.168.8.1 --subnet-mask 255.255.255.0 --pool-start 192.168.8.50 --pool-end 192.168.8.254
```

After validation, a non-root path can be tested with Linux capabilities:

```bash
sudo setcap cap_net_bind_service,cap_net_raw+ep ./bmc-dhcp
```

## Deb and RPM

Build installer packages from an already built target binary:

```bash
TARGET_TRIPLE=x86_64-unknown-linux-gnu DEB_ARCH=amd64 ./packaging/linux/package-deb.sh
TARGET_TRIPLE=x86_64-unknown-linux-gnu RPM_ARCH=x86_64 ./packaging/linux/package-rpm.sh
```

Outputs:

```text
dist/bmc-dhcp_<version>_<arch>.deb
dist/bmc-dhcp-<version>-1.<arch>.rpm
```

The deb and rpm packages install `/usr/bin/bmc-dhcp`, documentation, and `validate-linux-host.sh`. They do not install a background service by default; this tool is intentionally run on demand for isolated BMC maintenance links.
