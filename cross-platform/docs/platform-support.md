# bmc-dhcp Platform Support

## Support Levels

- **Verified**: Tested with real hardware or a DHCP client on that OS.
- **Build-ready**: Code paths and packaging guidance exist, but this checkout has not run hardware validation on that OS.
- **Planned**: Listed for product scope, pending validation.

## Windows

| OS | Status | Notes |
| --- | --- | --- |
| Windows 10 | Build-ready | Run as Administrator. Allow UDP 67/68 in Windows Defender Firewall if prompted. |
| Windows 11 | Build-ready | Run as Administrator. USB Ethernet adapters should be checked with `--list-interfaces`. |
| Windows Server 2019 | Build-ready | Intended for remote console or maintenance jump-box use. |
| Windows Server 2022 | Build-ready | Same privilege and firewall requirements as desktop Windows. |
| Windows Server 2025 | Planned | Keep in matrix for release validation. |

Windows zip artifacts are produced by `packaging/windows/package-zip.sh` or by `scripts/package-release-matrix.sh --build` when the Windows Rust target is installed locally.
Run `scripts/Validate-WindowsHost.ps1` on a Windows host to collect safe validation output before using `-RunReal` on an isolated BMC link.
Cross-building Windows GNU targets from macOS also requires mingw-w64 linker tools; MSVC artifacts should be built on Windows.

## International Linux

| OS Family | Status | Notes |
| --- | --- | --- |
| Ubuntu LTS / Debian Stable | Build-ready | Primary Linux validation target. Use `sudo` first; `setcap` can be documented after hardware validation. |
| Fedora | Build-ready | Validate firewalld behavior before marking Verified. |
| RHEL / Rocky / Alma / CentOS Stream | Build-ready | RPM package path is planned; tarball works as the fallback artifact. |
| openSUSE Leap / Tumbleweed | Planned | Validate interface naming and firewall behavior. |
| Arch Linux | Planned | Tarball-first distribution. |

## Domestic Linux

| OS | Status | Notes |
| --- | --- | --- |
| openEuler | Planned | RPM-like packaging is expected; validate firewall and default security policy. |
| 统信 UOS | Planned | Deb-like packaging is expected; validate desktop privilege prompts separately. |
| 麒麟 Kylin | Planned | Validate x86_64 first, then aarch64. |
| Deepin | Planned | Deb-like packaging is expected. |
| 龙蜥 Anolis | Planned | RPM-like packaging is expected. |

Linux tarball artifacts are produced by `packaging/linux/package-tarball.sh` or by `scripts/package-release-matrix.sh --build` when the Linux Rust target is installed locally. GNU Linux targets cover most mainstream server distributions; musl is kept for portable tarball validation.
Run `scripts/validate-linux-host.sh` on a Linux host to collect safe validation output before using `RUN_REAL=1` on an isolated BMC link.
Cross-building Linux GNU or musl targets from macOS also requires matching target linker support.

## macOS

The macOS product path remains the existing SwiftUI app and helper. The Rust CLI can run dry-run, diagnostics, and interface listing on macOS, but real DHCP transport is intentionally disabled in this phase.

## First Hardware Validation Checklist

Use `hardware-validation.md` as the full checklist. A short version:

1. Connect one wired adapter to an isolated BMC management port or isolated switch.
2. Give the local adapter a static IPv4 address, for example `192.168.8.1/24`.
3. Run `bmc-dhcp --list-interfaces --json` and confirm the interface ID.
4. Run `sudo bmc-dhcp serve --interface <id> --server-ip 192.168.8.1 --subnet-mask 255.255.255.0 --pool-start 192.168.8.50 --pool-end 192.168.8.254`, where `--server-ip` is the IPv4 address currently configured on `<id>`.
5. Confirm the BMC receives an address and its web page opens at `http://<assigned-ip>/`.
6. Stop with `Ctrl+C`.
7. Run `bmc-dhcp diagnose --interface <id> --output bmc-dhcp-diagnose.md`.
