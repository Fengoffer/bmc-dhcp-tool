using System;
using System.Linq;
using System.Net.NetworkInformation;
using System.Text.RegularExpressions;

namespace DhcpTool
{
    public static class InterfacesTests
    {
        static void Check(bool passed, string description)
        {
            if (!passed) throw new Exception("Interfaces test failed: " + description);
        }

        public static void Run()
        {
            Check(Interfaces.Range("192.168.8.1", "255.255.255.0")
                .SequenceEqual(new[] { "192.168.8.2", "192.168.8.254" }), "first address");
            Check(Interfaces.Range("192.168.8.254", "255.255.255.0")
                .SequenceEqual(new[] { "192.168.8.1", "192.168.8.253" }), "last address");
            Check(Interfaces.Range("10.0.0.35", "255.255.255.224")
                .SequenceEqual(new[] { "10.0.0.36", "10.0.0.62" }), "subnet");
            Check(Interfaces.Range("10.1.2.255", "255.255.0.0")
                .SequenceEqual(new[] { "10.1.3.0", "10.1.255.254" }), "cross octet");
            Check(Interfaces.Range("172.16.0.6", "255.255.255.252")
                .SequenceEqual(new[] { "172.16.0.5", "172.16.0.5" }), "one available host");
            foreach (var mask in new[] { "255.255.255.254", "255.255.255.255", "255.0.255.0", "", "255." })
                Check(Interfaces.Range("192.168.8.1", mask).SequenceEqual(new[] { "", "" }), "empty range");

            Check(Interfaces.Eligible(NetworkInterfaceType.Ethernet, "USB", "Realtek USB GbE Family Controller", 0x84), "USB physical");
            Check(Interfaces.Eligible(NetworkInterfaceType.GigabitEthernet, "有线", "ASIX AX88179", null), "USB without registry");
            foreach (var type in new[] { NetworkInterfaceType.Tunnel, NetworkInterfaceType.Wireless80211, NetworkInterfaceType.Loopback })
                Check(!Interfaces.Eligible(type, "LAN", "", 4), "reject non-ethernet");
            foreach (var description in new[] { "Hyper-V", "VMware", "VirtualBox", "TAP-Windows", "WireGuard", "VPN", "蓝牙" })
                Check(!Interfaces.Eligible(NetworkInterfaceType.Ethernet, "LAN", description, null), "reject virtual adapters");
            Check(!Interfaces.Eligible(NetworkInterfaceType.Ethernet, "LAN", "Ethernet", 1), "driver virtual bit");

            var connected = new Adapter { Id = "first", Index = 3, Mac = "00:11:22:33:44:55", Name = "Maintenance", Connected = true };
            var other = new Adapter { Id = "other", Index = 1, Connected = false };
            string[] gateways = { "192.168.8.1", "0.0.0.0" };
            string[] dns = { "10.0.0.1", "::1", "10.0.0.1", "10.0.0.2" };
            var fixedAddress = Interfaces.Create(connected, "192.168.8.250", "255.255.255.0", true, gateways, dns);
            var secondary = Interfaces.Create(connected, "10.0.0.4", "255.255.255.0", false, gateways, dns);
            var noCable = Interfaces.Create(other, "10.0.0.5", "255.255.255.0", true, gateways, dns);
            Check(Interfaces.Create(other, "10.0.0.5", "255.255.255.0", false, gateways, dns) == null, "ignore expired DHCP");
            Check(Interfaces.Create(connected, "0.0.0.0", "255.255.255.0", true, gateways, dns) == null, "ignore placeholders");
            var rows = Interfaces.Sort(new[] { noCable, secondary, fixedAddress, fixedAddress, null });
            Check(rows.Length == 3 && rows[0].IP == "192.168.8.250" && rows[1].IP == "10.0.0.4" &&
                !rows[2].Connected && rows[0].Id == rows[1].Id, "multi-IP selection, order and deduplication");
            Check(rows[0].Gateway == "192.168.8.1" && rows[1].Gateway == "" &&
                rows[0].Dns == "10.0.0.1, 10.0.0.2", "per-subnet gateway and filtered DNS");

            // No address details are logged. An offline host with no Ethernet NICs is valid.
            var local = Interfaces.Read();
            Check(local.Select(row => row.Id + "@" + row.IP).Distinct().Count() == local.Length, "unique host rows");
            foreach (var adapter in local)
            {
                Guid id;
                Check(Guid.TryParse(adapter.Id, out id) && adapter.Index > 0 &&
                    Regex.IsMatch(adapter.Mac, "^([0-9A-F]{2}:){5}[0-9A-F]{2}$") &&
                    !string.IsNullOrWhiteSpace(adapter.Name) && !string.IsNullOrWhiteSpace(adapter.IP) &&
                    !string.IsNullOrWhiteSpace(adapter.Mask) && adapter.Gateway != null && adapter.Dns != null,
                    "complete adapter information");
            }
        }
    }
}
