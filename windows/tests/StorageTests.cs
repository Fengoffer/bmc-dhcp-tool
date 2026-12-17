using System;
using System.IO;
using System.Text;

namespace DhcpTool
{
    public static class StorageTests
    {
        static void Check(bool value, string description)
        {
            if (!value) throw new Exception("Storage test failed: " + description);
        }

        public static void Run()
        {
            var root = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(),
                "DHCP 存储测试 " + Guid.NewGuid().ToString("N")));
            try
            {
                Check(Storage.ConfigPath(root.FullName) == Path.Combine(Environment.GetFolderPath(
                    Environment.SpecialFolder.LocalApplicationData), "BmcDhcpTool", "settings.json"),
                    "per-user location");
                File.WriteAllText(Path.Combine(root.FullName, "portable.flag"), "");
                string path = Storage.ConfigPath(root.FullName);
                Check(path == Path.Combine(root.FullName, "data", "settings.json"), "portable location");
                var defaults = Storage.Load(path);
                Check(!defaults.Auto && defaults.Minutes == "0" && !File.Exists(path),
                    "safe defaults and no writes on load");
                var original = new Settings {
                    Id = "以太网 {A}", IP = "192.168.8.1", OriginalMask = "255.255.255.0",
                    Start = "192.168.8.50", End = "192.168.8.59", Mask = "255.255.255.128",
                    Gateway = "192.168.8.2", Dns = "192.168.8.3, 192.168.8.4", Minutes = "5", Auto = true
                };
                Storage.Save(path, original);
                Settings copy = Storage.Load(path);
                Check(copy.Auto && copy.Minutes == "5" && copy.Id == original.Id && copy.IP == original.IP &&
                    copy.Mask == original.Mask && copy.OriginalMask == original.OriginalMask &&
                    copy.Start == original.Start && copy.End == original.End &&
                    copy.Gateway == original.Gateway && copy.Dns == original.Dns, "settings round trip");
                bool locked = false;
                using (File.Open(path, FileMode.Open, FileAccess.Read, FileShare.None))
                {
                    try { Storage.Save(path, new Settings()); }
                    catch (IOException) { locked = true; }
                }
                Check(locked && Storage.Load(path).Minutes == "5" &&
                    Directory.GetFiles(Path.GetDirectoryName(path), "*.tmp").Length == 0,
                    "failed replacement preserves the old settings and removes temporary data");
                Storage.Save(path, new Settings());
                Check(Storage.Load(path).Minutes == "0", "replacement");
                File.WriteAllText(path, "null");
                bool invalid = false;
                try { Storage.Load(path); }
                catch (InvalidDataException) { invalid = true; }
                Check(invalid, "invalid data reported");

                string report = Path.Combine(root.FullName, "诊断.md");
                Storage.Export(report, new Settings(), null, null, null, null, "未运行");
                string text = File.ReadAllText(report);
                Check(text.Contains("暂无租约") && text.Contains("暂无探测结果") && text.Contains("暂无日志") &&
                    text.Contains("未选择"), "empty diagnostic report");
                var nic = new Adapter { Id = original.Id, IP = original.IP, Name = "有线网卡",
                    Mask = original.OriginalMask, Index = 42, Connected = true };
                var now = DateTime.Now;
                var lease = new Lease { IP = original.Start, Mac = "00:11:22:33:44:55",
                    HostName = "demo\u0060\r\n## unsafe", VendorClass = "Example BMC", Assigned = now,
                    Expires = now.AddMinutes(5) };
                var device = new Device { IP = "192.168.8.77", Mac = "00:11:22:33:44:66",
                    Source = "ARP", Seen = now };
                Storage.Export(report, original, new[] { nic }, new[] { lease }, new[] { device },
                    new[] { "收到请求" }, "运行中");
                text = File.ReadAllText(report, new UTF8Encoding(false, true));
                foreach (string item in new[] { "1.1.0", "生成时间", "系统", "运行中", original.Id,
                    original.IP, original.Mask, original.OriginalMask, original.Start, original.End,
                    original.Dns, original.Gateway, nic.Name, lease.Mac, lease.VendorClass,
                    device.Source, device.IP, device.Mac, "收到请求" })
                    Check(text.Contains(item), "report includes " + item);
                Check(!text.Contains("\n## unsafe"), "device-supplied Markdown stays inline");
            }
            finally { root.Delete(true); }
        }
    }
}
