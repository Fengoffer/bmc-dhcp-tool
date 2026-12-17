# bmc-dhcp Hardware Validation Checklist

Use this checklist before marking an OS as **Verified** in `platform-support.md`.

## Test Setup

- One test host running the target OS.
- One wired NIC connected only to a BMC management port or an isolated switch with BMC ports.
- No office, production, or existing DHCP network on the selected NIC.
- Local static IPv4 on the selected NIC, for example `192.168.8.1/24`.
- One BMC configured for DHCP, or one DHCP client simulator connected to the isolated link.

## Linux Validation

1. Build or unpack the Linux artifact.
2. Confirm the binary runs:

   ```bash
   ./bmc-dhcp --help
   ./bmc-dhcp --list-interfaces --json
   ```

3. Confirm the selected interface appears with the expected IPv4 address and is not loopback.
4. Run diagnostics:

   ```bash
   ./bmc-dhcp diagnose --interface <interface> --output bmc-dhcp-diagnose.md
   ```

5. Start DHCP with sudo:

   ```bash
   sudo ./bmc-dhcp serve \
     --interface <interface> \
     --server-ip 192.168.8.1 \
     --subnet-mask 255.255.255.0 \
     --pool-start 192.168.8.50 \
     --pool-end 192.168.8.254
   ```

6. Confirm the BMC receives an address in the pool.
7. Open `http://<assigned-ip>/` from the test host.
8. Stop with `Ctrl+C`.
9. Confirm `67/UDP` is released:

   ```bash
   sudo ss -lunp | grep ':67 ' || true
   ```

10. Optional non-root validation:

    ```bash
    sudo setcap cap_net_bind_service,cap_net_raw+ep ./bmc-dhcp
    ./bmc-dhcp serve --interface <interface> --server-ip 192.168.8.1 --subnet-mask 255.255.255.0 --pool-start 192.168.8.50 --pool-end 192.168.8.254
    ```

## Windows Validation

1. Build or unpack the Windows artifact.
2. Open Windows Terminal or PowerShell as Administrator.
3. Confirm the binary runs:

   ```powershell
   .\bmc-dhcp.exe --help
   .\bmc-dhcp.exe --list-interfaces --json
   ```

4. Confirm the selected Ethernet adapter appears with the expected IPv4 address.
5. Run diagnostics:

   ```powershell
   .\bmc-dhcp.exe diagnose --interface "Ethernet" --output bmc-dhcp-diagnose.md
   ```

6. Start DHCP:

   ```powershell
   .\bmc-dhcp.exe serve --interface "Ethernet" --server-ip 192.168.8.1 --subnet-mask 255.255.255.0 --pool-start 192.168.8.50 --pool-end 192.168.8.254
   ```

7. If Windows Defender Firewall prompts, allow private-network UDP traffic for the tool.
8. Confirm the BMC receives an address in the pool.
9. Open `http://<assigned-ip>/`.
10. Stop with `Ctrl+C`.

## Pass Criteria

- Interface list identifies the correct adapter and IPv4.
- Startup rejects a missing adapter with `interface_not_found`.
- Startup rejects a `--server-ip` that is not on the selected adapter with `interface_address_changed`.
- Startup rejects occupied `67/UDP` with `port_in_use`.
- Startup rejects insufficient privileges with `permission_denied`.
- The BMC receives one address from the configured pool.
- Repeated requests from the same BMC keep the same address during the run.
- `Ctrl+C` stops the service and releases the port.
- Diagnostics file includes interface, privilege, and port preflight information.

## Evidence to Capture

- OS name and version.
- CPU architecture.
- `bmc-dhcp --version`.
- `bmc-dhcp --list-interfaces --json` output.
- `bmc-dhcp-diagnose.md`.
- Screenshot or log showing the BMC web UI opened at the assigned address.
