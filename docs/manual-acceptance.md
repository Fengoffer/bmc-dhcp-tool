# Manual Acceptance Checklist

Use this checklist on a Mac running macOS 13 or newer.

## Setup

1. Connect the Mac wired adapter directly to a BMC management port, or to a small isolated switch with BMC ports.
2. Open macOS System Settings.
3. Configure the wired adapter with a static IPv4 address, for example `192.168.8.1`.
4. Use subnet mask `255.255.255.0`.
5. Leave router and DNS empty for this adapter.

## App Flow

1. Launch DHCP 工具.
2. Confirm the wired adapter appears in the network interface picker.
3. Select the wired adapter.
4. Enter start address `192.168.8.50` and end address `192.168.8.80`.
5. Confirm the app shows `可分配范围：192.168.8.50 - 192.168.8.80`.
6. Click `启动 DHCP`.
7. Approve administrator prompts if macOS shows them.
8. Power cycle or reset the BMC network interface if it does not request DHCP immediately.

## Expected Result

- The lease table shows the BMC MAC address.
- The assigned IP starts at `192.168.8.50` and stays within the configured end address.
- Clicking `复制` places the assigned IP on the clipboard.
- Clicking `打开` opens `http://<assigned-ip>/` in the default browser.
- DHCP logs show Discover and Offer/Ack activity.
- DHCP responses do not include gateway or DNS.
- Quitting the app stops DHCP service.

## Direct cable switching

1. With the adapter still attached to the Mac, disconnect the far end. Confirm the configured adapter and its IPv4 address remain selectable. Start DHCP and check that the button shows `启动中...` until binding succeeds.
2. Use a lease setting of `0`. Connect A, wait for an ACK, then disconnect A. Verify the lease disappears and DHCP stays running. Connect B without restarting the service. Repeat with a rapid unplug and reconnect.
3. Stop DHCP, set the lease to 5 minutes, and start it again. With a clear pool, connect A through J in turn. Check for ten distinct addresses and ten rows. Verify that unplugging the cable leaves earlier entries visible.
4. Return to A in the fourth minute. Verify its original address and MAC, confirm a fresh response or DHCP transaction in the log, and check that A retains its address past its original expiry. Other disconnected devices should expire independently. A BMC that clears its IP on link loss must request DHCP again.
   - Repeat with a management port that needs more than four seconds to restore IPv4. Check for one extension of A's reservation even if the port sends no DHCP packet. A stale ARP entry alone must never extend the reservation.
   - Reconnect close to the expiry time. Once A receives an Offer, confirm that the next client cannot obtain the same address during the offer hold.
   - Repeat with J at the end of the pool. Check that a request received just before expiry keeps J's original IP even if carrier notification or verification finishes later. A request arriving at expiry must not revive the old reservation.
   - For a management port that sometimes omits Option 61, confirm the same MAC retains its original address and only one row. When the first neighbor check is inconclusive, check for a reply after verification without a second client request. Unplugging the cable or releasing the lease must cancel the pending reply.
5. Compare the time from link-up to the first client packet with the Offer and ACK timestamps. Record the adapter, BMC model, and any ARP or send failures if a delay recurs. Run these checks for both local and privileged-helper modes.
6. With two wired adapters present, start DHCP on the first and refresh the adapter list while startup is pending. Confirm that the selected interface matches the actual binding. If the Mac sleeps during startup, verify that waking it does not resume the cancelled request.
7. On a wired adapter with two IPv4 addresses, remove only the selected IP. The picker should retain the bound address and show that it is waiting for recovery. Restore that exact IP and verify the service continues. Remove the adapter, stop DHCP and check that the next start cannot use the removed adapter.
8. With auto-start enabled and two isolated adapters attached, remove the serving adapter and stop DHCP. Reinsert it while the other adapter is selected. The app must stay stopped. Adding another IPv4 to the selected adapter must also leave DHCP stopped.
9. Remove the selected IPv4 before preflight completes. No helper should be started with the old address. After switching to a different subnet, verify that the lease table contains only addresses from the new pool.
10. If an ARP entry initially cannot be verified, check that a request received just before expiry keeps its address while verification completes. A free address can be ACKed for that request without waiting for the BMC to retransmit. A pending reply must be discarded on release, disconnect or after 15 seconds. Once a MAC-only request is ACKed, a matching DECLINE should quarantine that address and a matching RELEASE should make it reusable.
11. Repeat a pending renewal with the same transaction ID just across expiry. Confirm a single ACK for the original IP. Supersede another pending renewal with a rejected request and verify that a later DISCOVER alone does not restore the expired ACK.
12. With a BMC that omits Option 61 in REQUEST, release the address and have an isolated test peer take it. A new DISCOVER from the first BMC within 15 seconds must skip the occupied address. Repeat after a retained restart and verify that a matching DECLINE is honored.
13. Restart with a five-minute lease and the original silent BMC already connected. Confirm a fresh reply renews only that entry. Repeat with the peer absent to ensure no extension occurs from cached information alone.
14. Switch between two adapters using the same subnet, then narrow the address pool. No late event should populate the new service from the previous one. Change the adapter from 192.168.8.1/24 to /28 and check that the automatic range ends at .14. Repeat with a valid custom range and verify it is preserved.
15. Start with the saved adapter missing and a different wired network present. Clicking Start must leave the selection and saved range intact. Attach the saved adapter with its secondary address listed first. Confirm that only the saved IPv4 and pool are used.
16. Change only the lower bound of an automatic pool and leave the upper bound at .254. Widen the system subnet to /23 and relaunch. Confirm that the pool still ends at the original .254. After narrowing to /28, verify that an invalid custom range blocks startup.
17. In the isolated fixture, delay the first neighbor lookup beyond two seconds and withhold all client retransmissions. Confirm an OFFER after a fresh successful lookup. Repeat with one free address, a failed reply, and an unplug before retry. No lease may appear before delivery, and no deferred reply may reach the next cable.
18. Simulate a helper failure before the start reply, then deliver a late success. The UI should stay editable and show the failure. Repeat with late lease notifications from a previous connection while using the same subnet on another adapter.

## Troubleshooting

- If no wired adapter appears, configure a static IPv4 address in macOS first.
- If the helper cannot bind the DHCP port, confirm the helper is approved and running with privileges.
- If the BMC keeps its old address, reset the BMC management network or wait for its DHCP retry.
- Use an isolated link or small switch. Do not run this tool on a production network.

## IP Discovery

1. Open `IP 探测`.
2. Select the wired adapter.
3. Launch with `sudo swift run DHCPToolApp` when testing unknown subnets, so the app can temporarily add common /24 addresses to the selected adapter.
4. Click `开始探测`.
5. Confirm progress text updates and the footer explains temporary adapter addresses.
6. If a known BMC is in a common subnet, confirm it appears in the result table.
7. Confirm `复制` copies the IP and `打开` opens `http://<ip>/`.
8. Click `停止探测` and confirm progress stops.
9. Confirm temporary adapter aliases are removed after stop or completion.
