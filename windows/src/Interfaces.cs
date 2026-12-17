using Microsoft.Win32;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security;

namespace DhcpTool
{
    internal static class Interfaces
    {
        // Match AppViewModel.defaultRange, including the last usable host case.
        public static string[] Range(string ip, string mask)
        {
            var empty = new[] { "", "" };
            uint server, m;
            try
            {
                server = DhcpSettings.Parse(ip, "IP");
                m = DhcpSettings.Parse(mask, "子网掩码");
            }
            catch (ArgumentException) { return empty; }
            if (m == 0 || (~m & (~m + 1)) != 0 || ~m <= 2) return empty;
            uint network = server & m, last = (network | ~m) - 1;
            return new[] {
                DhcpSettings.Text(server < last ? server + 1 : network + 1),
                DhcpSettings.Text(server == last ? last - 1 : last)
            };
        }

        const string AdapterClass = @"SYSTEM\CurrentControlSet\Control\Class\{4D36E972-E325-11CE-BFC1-08002BE10318}";
        const string TcpSettings = @"SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\";

        // The virtual/physical flags come from the network driver's NCF
        // characteristics. Read-only metadata is optional on restricted desktops.
        static void ReadKey(string path, Action<RegistryKey> read)
        {
            try
            {
                using (var key = Registry.LocalMachine.OpenSubKey(path, false))
                    if (key != null) read(key);
            }
            catch (UnauthorizedAccessException) { }
            catch (SecurityException) { }
            catch (IOException) { }
        }

        static Dictionary<Guid, int> DriverFlags()
        {
            var flags = new Dictionary<Guid, int>();
            ReadKey(AdapterClass, root => {
                foreach (string subkey in root.GetSubKeyNames())
                {
                    int number;
                    if (!int.TryParse(subkey, out number)) continue;
                    ReadKey(AdapterClass + @"\" + subkey, key => {
                        Guid id;
                        object bits = key.GetValue("Characteristics");
                        if (bits is int && Guid.TryParse(key.GetValue("NetCfgInstanceId") as string, out id))
                            flags[id] = (int)bits;
                    });
                }
            });
            return flags;
        }

        static readonly string[] Excluded = {
            "virtual", "虚拟", "vmware", "vmnet", "hyper-v", "vethernet", "vbox", "virtio",
            "tunnel", "隧道", "loopback", "回环", "bridge", "网桥", "vpn", "tap-windows",
            "wireguard", "wintun", "tailscale", "zerotier", "wan miniport", "bluetooth", "蓝牙",
            "802.11", "wireless", "wi-fi", "wlan", "无线"
        };

        internal static bool Eligible(NetworkInterfaceType type, string name, string description, int? driverFlags)
        {
            if (!DiscoveryNative.Wired(type)) return false;
            if (driverFlags.HasValue && (driverFlags.Value & 7) != 4) return false;
            string label = (name + " " + description).ToLowerInvariant();
            return !Excluded.Any(label.Contains);
        }

        internal sealed class Candidate
        {
            internal Adapter Adapter;
            internal bool Manual;
        }

        static bool ValidAddress(uint ip)
        {
            return (ip >> 24) != 0 && (ip >> 24) != 127 && (ip >> 24) < 224;
        }

        internal static Candidate Create(Adapter nic, string ip, string mask, bool manual,
            IEnumerable<string> gateways, IEnumerable<string> dns)
        {
            if (!nic.Connected && !manual) return null;
            uint address, subnet;
            try
            {
                address = DhcpSettings.Parse(ip, "IP");
                subnet = DhcpSettings.Parse(mask, "掩码");
            }
            catch (ArgumentException) { return null; }
            if (!ValidAddress(address) || subnet == 0 || (~subnet & (~subnet + 1)) != 0) return null;
            uint network = address & subnet, broadcast = network | ~subnet;
            if (~subnet > 1 && (address == network || address == broadcast)) return null;
            // When an interface owns multiple IPv4s, its default gateway might
            // only belong to one of those networks.
            uint gateway = Addresses(gateways).FirstOrDefault(g => g > network && g < broadcast && g != address);
            return new Candidate {
                Manual = manual,
                Adapter = new Adapter {
                    Id = nic.Id, Index = nic.Index, Name = nic.Name, Mac = nic.Mac,
                    Connected = nic.Connected, IP = DhcpSettings.Text(address), Mask = DhcpSettings.Text(subnet),
                    Gateway = gateway == 0 ? "" : DhcpSettings.Text(gateway),
                    Dns = string.Join(", ", Addresses(dns).Distinct().Select(DhcpSettings.Text))
                }
            };
        }

        static IEnumerable<uint> Addresses(IEnumerable<string> entries)
        {
            foreach (string entry in entries)
            {
                uint value;
                try { value = DhcpSettings.Parse(entry, "地址"); }
                catch (ArgumentException) { continue; }
                if (ValidAddress(value)) yield return value;
            }
        }

        internal static Adapter[] Sort(IEnumerable<Candidate> list)
        {
            return list.Where(x => x != null)
                .OrderByDescending(x => x.Adapter.Connected).ThenByDescending(x => x.Manual)
                .ThenBy(x => x.Adapter.Index).ThenBy(x => DhcpSettings.Parse(x.Adapter.IP, "IP"))
                .GroupBy(x => x.Adapter.Id + "@" + x.Adapter.IP, StringComparer.OrdinalIgnoreCase)
                .Select(group => group.First().Adapter).ToArray();
        }

        static string[] Values(RegistryKey key, string name)
        {
            object value = key.GetValue(name);
            return value as string[] ?? (value as string ?? "").Split(
                new[] { ',', ' ', '\t', ';' }, StringSplitOptions.RemoveEmptyEntries);
        }

        static void ReadAdapter(NetworkInterface nic, List<Candidate> all)
        {
            if (!nic.Supports(NetworkInterfaceComponent.IPv4)) return;
            var props = nic.GetIPProperties();
            var v4 = props.GetIPv4Properties();
            var mac = nic.GetPhysicalAddress().GetAddressBytes();
            if (v4 == null || v4.Index <= 0 || mac.Length != 6 || mac.All(b => b == 0) || (mac[0] & 1) != 0) return;
            var item = new Adapter {
                Id = nic.Id, Index = v4.Index, Name = string.IsNullOrEmpty(nic.Name) ? nic.Description : nic.Name,
                Mac = BitConverter.ToString(mac).Replace('-', ':'), Connected = nic.OperationalStatus == OperationalStatus.Up
            };
            string[] gateways = props.GatewayAddresses.Where(g => g.Address.AddressFamily == AddressFamily.InterNetwork)
                .Select(g => g.Address.ToString()).ToArray();
            string[] dns = props.DnsAddresses.Where(d => d.AddressFamily == AddressFamily.InterNetwork)
                .Select(d => d.ToString()).ToArray();

            // Windows can hide the live unicast list on media disconnect. Recover
            // only the saved, static IPv4 configuration for this exact adapter.
            if (!item.Connected)
                ReadKey(TcpSettings + nic.Id, key => {
                    if (!object.Equals(key.GetValue("EnableDHCP"), 0)) return;
                    var ips = Values(key, "IPAddress");
                    var masks = Values(key, "SubnetMask");
                    var routes = Values(key, "DefaultGateway").Concat(gateways);
                    var servers = Values(key, "NameServer").Concat(dns);
                    for (int i = 0; i < Math.Min(ips.Length, masks.Length); ++i)
                        all.Add(Create(item, ips[i], masks[i], true, routes, servers));
                });
            foreach (var ip in props.UnicastAddresses)
            {
                if (ip.Address.AddressFamily != AddressFamily.InterNetwork || ip.IPv4Mask == null) continue;
                if (item.Connected && ip.DuplicateAddressDetectionState != DuplicateAddressDetectionState.Preferred) continue;
                bool manual = ip.PrefixOrigin == PrefixOrigin.Manual ||
                    (!v4.IsDhcpEnabled && ip.PrefixOrigin != PrefixOrigin.Dhcp && ip.PrefixOrigin != PrefixOrigin.WellKnown);
                all.Add(Create(item, ip.Address.ToString(), ip.IPv4Mask.ToString(), manual, gateways, dns));
            }
        }

        public static Adapter[] Read()
        {
            var flags = DriverFlags();
            var all = new List<Candidate>();
            foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
            {
                Guid id;
                int bits;
                if (!Guid.TryParse(nic.Id, out id)) continue;
                if (!Eligible(nic.NetworkInterfaceType, nic.Name, nic.Description,
                    flags.TryGetValue(id, out bits) ? (int?)bits : null)) continue;
                try { ReadAdapter(nic, all); }
                catch (NetworkInformationException) { } // Unplugged during enumeration.
            }
            return Sort(all);
        }
    }
}
