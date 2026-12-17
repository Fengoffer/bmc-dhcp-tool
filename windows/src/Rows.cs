using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Web.Script.Serialization;

namespace DhcpTool
{
    internal sealed class Row
    {
        public string IP { get; private set; }
        public string Mac { get; private set; }
        public string Vendor { get; private set; }
        public string Hint { get; private set; }
        public string Host { get; private set; }
        public string VendorClass { get; private set; }
        public string Time { get; private set; }
        public string Source { get; private set; }
        public string Confidence { get; private set; }
        public string Notes { get; private set; }
        public string Timing { get; private set; }

        private static readonly Lazy<Dictionary<string, string>> Vendors =
            new Lazy<Dictionary<string, string>>(ReadVendors);

        private static Dictionary<string, string> ReadVendors()
        {
            var index = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            using (var stream = typeof(Row).Assembly.GetManifestResourceStream("VendorOUI.json"))
            {
                if (stream == null) return index;
                using (var reader = new StreamReader(stream))
                {
                    var entries = new JavaScriptSerializer().Deserialize<Dictionary<string, string>[]>(reader.ReadToEnd());
                    foreach (var item in entries)
                        index[item["assignment"]] = item["vendor"];
                }
            }
            return index;
        }

        // IEEE MA-L, MA-M and MA-S registrations have different prefix lengths.
        internal static string Lookup(string mac, IDictionary<string, string> index)
        {
            string hex = new string((mac ?? "").Where(Uri.IsHexDigit).ToArray()).ToUpperInvariant();
            for (int length = Math.Min(hex.Length, 12); length >= 6; length--)
            {
                string vendor;
                if (index.TryGetValue(hex.Substring(0, length), out vendor)) return vendor;
            }
            return "未知";
        }

        // Keep the order of BMCFingerprint.swift. Generic BMC tokens come last.
        private static readonly string[][] Rules = {
            new[] { "Dell iDRAC", "idrac", "integrated dell remote access controller", "dell remote access" },
            new[] { "HPE iLO", "ilo", "integrated lights-out", "hpe ilo", "hp ilo" },
            new[] { "Lenovo XClarity / IMM", "xclarity", "imm2", "integrated management module", "lenovo bmc" },
            new[] { "H3C HDM", " hdm", "h3c hdm", "new h3c" },
            new[] { "Huawei iBMC", "ibmc", "huawei bmc", "huawei" },
            new[] { "xFusion iBMC", "xfusion", "super fusion" },
            new[] { "Inspur BMC", "inspur", "langchao" },
            new[] { "PowerLeader BMC", "powerleader", "baode" },
            new[] { "Supermicro IPMI", "supermicro", "super micro" },
            new[] { "IPMI / BMC", "ipmi", "baseboard management controller", "bmc" }
        };

        private static string Fingerprint(Lease lease)
        {
            string text = (" " + lease.HostName + " " + lease.VendorClass).ToLowerInvariant();
            foreach (var rule in Rules)
                for (int i = 1; i < rule.Length; i++)
                    if (text.Contains(rule[i])) return rule[0];
            return "-";
        }

        private static string Value(string text) { return string.IsNullOrWhiteSpace(text) ? "-" : text; }

        private static string Format(DateTime value, bool full)
        {
            if (value == DateTime.MinValue) return "-";
            if (value.Kind == DateTimeKind.Utc) value = value.ToLocalTime();
            return value.ToString(full ? "yyyy-MM-dd HH:mm:ss" : "HH:mm:ss", CultureInfo.InvariantCulture);
        }

        private Row(string ip, string mac, DateTime time)
        {
            IP = ip;
            Mac = Value(mac);
            Time = Format(time, false);
            Vendor = Lookup(mac, Vendors.Value);
        }

        public Row(Lease lease) : this(lease.IP, lease.Mac, lease.Assigned)
        {
            Host = Value(lease.HostName);
            VendorClass = Value(lease.VendorClass);
            Hint = Fingerprint(lease);
            Source = "DHCP";
            Confidence = "高";
            Notes = "DHCP ACK";
            Timing = "分配于 " + Format(lease.Assigned, true) + "，服务端保留至 " + Format(lease.Expires, true);
        }

        public Row(Device device) : this(device.IP, device.Mac, device.Seen)
        {
            Source = Value(device.Source);
            Hint = Host = VendorClass = "-";
            Timing = "发现于 " + Format(device.Seen, true);
            // Confidence describes the IP-to-MAC mapping only. ARP alone cannot
            // identify a management controller, even when the OUI is known.
            bool fresh = Source == "主动 ARP";
            bool cached = Source == "被动 ARP";
            Confidence = Mac == "-" ? "低" : fresh ? "高" : cached ? "中" : "低";
            Notes = (fresh ? "ARP 应答" : cached ? "ARP 缓存" : "发现设备") + " · " + Time;
        }
    }
}
