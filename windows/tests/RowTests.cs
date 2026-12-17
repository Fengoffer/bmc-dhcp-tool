using System;
using System.Collections.Generic;

namespace DhcpTool
{
    public static class RowTests
    {
        private static void Equal(string actual, string expected)
        {
            if (actual != expected)
                throw new Exception("表格内容不符，预期 " + expected + "，实际 " + actual);
        }

        public static void Run()
        {
            var prefixes = new Dictionary<string, string> {
                { "AABBCC", "短" }, { "AABBCC0", "中" }, { "AABBCC001", "长" }
            };
            Equal(Row.Lookup("aa:bb:cc:00:10:00", prefixes), "长");
            Equal(Row.Lookup("aa-bb-cc-00-20-00", prefixes), "中");
            Equal(Row.Lookup("AABBCC102000", prefixes), "短");
            Equal(Row.Lookup(null, prefixes), "未知");
            var assigned = new DateTime(2026, 12, 15, 23, 58, 8);
            var lease = new Lease {
                IP = "192.168.8.50", Mac = "d0:43:1e:00:00:01", HostName = "test-bmc",
                VendorClass = "iDRAC", Assigned = assigned, Expires = assigned.AddMinutes(5)
            };
            var row = new Row(lease);
            Equal(row.Vendor, "戴尔 Dell");
            Equal(row.Hint, "Dell iDRAC");
            Equal(row.Host, "test-bmc");
            Equal(row.VendorClass, "iDRAC");
            Equal(row.Time, "23:58:08");
            Equal(row.Timing, "分配于 2026-12-15 23:58:08，服务端保留至 2026-12-16 00:03:08");
            Equal(new Row(new Lease { HostName = "IMM2-01" }).Hint, "Lenovo XClarity / IMM");
            Equal(new Row(new Lease { HostName = "example" }).Hint, "-");
            Equal(new Row(new Lease { VendorClass = "IPMI" }).Hint, "IPMI / BMC");
            Equal(new Row(new Lease { Mac = "44:03:77:4B:11:22" }).Vendor, "联想 Lenovo");
            var device = new Device {
                IP = lease.IP, Mac = "8c-1f-64-45-a0-01", Source = "主动 ARP", Seen = assigned
            };
            var active = new Row(device);
            Equal(active.Vendor, "浪潮信息 / 浪潮");
            Equal(active.Hint, "-");
            Equal(active.Confidence, "高");
            Equal(active.Notes, "ARP 应答 · 23:58:08");
            device.Source = "被动 ARP";
            var passive = new Row(device);
            Equal(passive.Hint, "-");
            Equal(passive.Confidence, "中");
            Equal(passive.Notes, "ARP 缓存 · 23:58:08");
            Equal(new Row(new Device()).Confidence, "低");
        }
    }
}
