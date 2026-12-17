# Windows Packaging

## Build

Build on Windows with the stable Rust toolchain:

```powershell
cd cross-platform
cargo build --release -p bmc-dhcp-cli
```

Output:

```text
target\release\bmc-dhcp.exe
```

The repository also includes a zip packaging script for installed Windows Rust targets:

```bash
cd cross-platform
TARGET_TRIPLE=x86_64-pc-windows-msvc ./packaging/windows/package-zip.sh
TARGET_TRIPLE=aarch64-pc-windows-msvc ./packaging/windows/package-zip.sh
TARGET_TRIPLE=x86_64-pc-windows-gnu ./packaging/windows/package-zip.sh
```

The release matrix wrapper can list and package all installed Windows/Linux targets:

```bash
./scripts/package-release-matrix.sh --list-targets
./scripts/package-release-matrix.sh --check-targets
./scripts/package-release-matrix.sh --build
```

When cross-building from macOS, GNU Windows targets need mingw-w64 tools such as `dlltool`, and MSVC targets are best built on Windows with the MSVC build tools installed.

## Run

Open PowerShell or Windows Terminal as Administrator:

```powershell
.\bmc-dhcp.exe --list-interfaces --json
.\bmc-dhcp.exe serve --interface "Ethernet" --server-ip 192.168.8.1 --subnet-mask 255.255.255.0 --pool-start 192.168.8.50 --pool-end 192.168.8.254
```

Allow UDP 67/68 in Windows Defender Firewall if prompted. Use only on an isolated BMC maintenance link.

## Host Validation

After extracting the zip on Windows, run the safe validation script before starting real DHCP:

```powershell
.\scripts\Validate-WindowsHost.ps1 -Binary .\bmc-dhcp.exe
```

Set the interface and address when validating a specific maintenance adapter:

```powershell
.\scripts\Validate-WindowsHost.ps1 -Binary .\bmc-dhcp.exe -Interface "Ethernet" -ServerIp 192.168.8.1
```

The script writes version, interface list, dry-run, diagnostics, missing-interface preflight output, `manifest.json`, `validation-summary.md`, and `support-bundle.zip` under `validation-windows` by default. It starts real DHCP only when `-RunReal` is provided.

## Release Artifacts

The Windows packaging script writes both a standalone executable and a zipped support bundle:

```text
dist/bmc-dhcp-<version>-<target-triple>.exe
dist/bmc-dhcp-<version>-<target-triple>.zip
```

Add an MSI only after real hardware validation confirms the administrator and firewall flow.
