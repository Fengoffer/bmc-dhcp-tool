# bmc-dhcp cross-platform CLI

`bmc-dhcp` is the Rust foundation for the Windows and Linux versions of DHCP 工具.

Phase 1 delivers the portable core and CLI dry-run path:

- IPv4 parsing and subnet validation.
- Address pool validation.
- DHCP packet encode/decode.
- Lease allocation and response engine.
- Chinese CLI output.
- JSON output for future GUI integration.
- Markdown diagnostics export.

Real Linux and Windows interface enumeration plus UDP 67/68 transport are intentionally scheduled for later phases.

Phase 2/3 adds the platform layer:

- IPv4 interface enumeration through system APIs.
- Linux interface classification from sysfs hints.
- Privilege and 67/UDP preflight.
- Linux `SO_BINDTODEVICE` transport entrypoint.
- Windows transport entrypoint for administrator-run validation.
- Packaging scaffolds for Linux tarballs and Windows release notes.

## Commands

```bash
cargo run -p bmc-dhcp-cli -- --list-interfaces
cargo run -p bmc-dhcp-cli -- serve --interface eth0 --server-ip 192.168.8.1 --subnet-mask 255.255.255.0 --pool-start 192.168.8.50 --pool-end 192.168.8.254 --dry-run
cargo run -p bmc-dhcp-cli -- serve --interface eth0 --server-ip 192.168.8.1 --subnet-mask 255.255.255.0 --pool-start 192.168.8.50 --pool-end 192.168.8.254 --dry-run --json
cargo run -p bmc-dhcp-cli -- diagnose --interface eth0 --output /tmp/bmc-dhcp-diagnose.md
```

Run the local release verification suite:

```bash
./scripts/verify-release.sh
```

List and check the Windows/Linux release target matrix:

```bash
./scripts/package-release-matrix.sh --list-targets
./scripts/package-release-matrix.sh --check
./scripts/package-release-matrix.sh --check-targets
```

Build all locally installed release targets:

```bash
./scripts/package-release-matrix.sh --build
```

Linux installer packages can also be built directly:

```bash
TARGET_TRIPLE=x86_64-unknown-linux-gnu ./packaging/linux/package-deb.sh
TARGET_TRIPLE=x86_64-unknown-linux-gnu ./packaging/linux/package-rpm.sh
```

The matrix covers x86_64 Linux, ARM64 Linux, LoongArch Linux, musl Linux, x86_64 Windows, and ARM64 Windows targets.
`--check-targets` reports Rust target installation plus likely linker/toolchain requirements; installed Rust targets may still need a platform linker when cross-building from macOS.

Run the safe host validation scripts after copying a built artifact to Linux or Windows:

```bash
./scripts/validate-linux-host.sh
```

```powershell
.\scripts\Validate-WindowsHost.ps1 -Binary .\bmc-dhcp.exe
```

Safe validation writes `manifest.json`, `validation-summary.md`, diagnostics, interface JSON, and a support bundle (`support-bundle.tar.gz` on Linux or `support-bundle.zip` on Windows) without starting real DHCP.

On Linux or Windows, remove `--dry-run` to start the real DHCP service after confirming the selected interface is connected only to an isolated BMC maintenance link.

## Safety

DHCP must only be used on an isolated maintenance link connected to BMC management ports or a small isolated switch. Do not start DHCP on office, production, or any network that already has a DHCP service.

## Platform Docs

- See `docs/platform-support.md` for the support matrix.
- See `docs/hardware-validation.md` for the real OS and BMC validation checklist.
- See `packaging/linux/README.md` for Linux packaging and permission notes.
- See `packaging/windows/README.md` for Windows administrator and firewall notes.
