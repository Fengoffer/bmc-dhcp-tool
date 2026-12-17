using System;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Web.Script.Serialization;

namespace DhcpTool
{
    internal sealed class Settings
    {
        public string Id, IP, OriginalMask, Start, End, Mask, Gateway, Dns;
        public string Minutes = "0";
        public bool Auto;
    }

    internal static class Storage
    {
        public static string ConfigFile
        {
            get { return ConfigPath(AppDomain.CurrentDomain.BaseDirectory); }
        }

        internal static string ConfigPath(string directory)
        {
            if (File.Exists(Path.Combine(directory, "portable.flag")))
                return Path.Combine(directory, "data", "settings.json");
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "BmcDhcpTool", "settings.json");
        }

        public static Settings Load(string path)
        {
            string text;
            try { text = File.ReadAllText(path, new UTF8Encoding(false, true)); }
            catch (FileNotFoundException) { return new Settings(); }
            catch (DirectoryNotFoundException) { return new Settings(); }
            var settings = new JavaScriptSerializer().Deserialize<Settings>(text);
            if (settings == null) throw new InvalidDataException("设置文件为空或格式不正确。");
            if (settings.Minutes == null) settings.Minutes = "0";
            return settings;
        }

        public static void Save(string path, Settings data)
        {
            if (data == null) throw new ArgumentNullException("data");
            WriteAtomic(path, new JavaScriptSerializer().Serialize(data), false);
        }

        // Rename within one directory, including on removable drives. Never truncate
        // the previous file if the drive is full or a reader has locked it.
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool MoveFileEx(string existing, string destination, uint flags);

        static void WriteAtomic(string path, string text, bool bom)
        {
            const uint ReplaceExisting = 1, WriteThrough = 8;
            string target = Path.GetFullPath(path);
            string directory = Path.GetDirectoryName(target);
            Directory.CreateDirectory(directory);
            string temp = Path.Combine(directory, Guid.NewGuid().ToString("N") + ".tmp");
            try
            {
                using (var file = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                using (var writer = new StreamWriter(file, new UTF8Encoding(bom)))
                {
                    writer.Write(text);
                    writer.Flush();
                    file.Flush(true);
                }
                if (!MoveFileEx(temp, target, ReplaceExisting | WriteThrough))
                {
                    var error = new Win32Exception(Marshal.GetLastWin32Error());
                    throw new IOException("无法保存文件 " + target + "。" + error.Message, error);
                }
            }
            finally
            {
                if (File.Exists(temp)) File.Delete(temp);
            }
        }

        // Host names, vendor classes and logs can contain device-supplied text.
        // Keep each value within a single Markdown code span.
        static string Value(string value, string missing = "未提供")
        {
            if (String.IsNullOrWhiteSpace(value)) return missing;
            return "\u0060" + value.Replace('\u0060', '｀').Replace('\r', ' ').Replace('\n', ' ')
                .Replace('\0', ' ') + "\u0060";
        }

        static string Time(DateTime time)
        {
            return time == DateTime.MinValue ? "未知" :
                time.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss zzz", CultureInfo.InvariantCulture);
        }

        public static void Export(string path, Settings data, Adapter[] adapters, Lease[] leases,
            Device[] devices, string[] log, string status)
        {
            if (data == null) throw new ArgumentNullException("data");
            adapters = adapters ?? new Adapter[0];
            leases = leases ?? new Lease[0];
            devices = devices ?? new Device[0];
            log = log ?? new string[0];
            Adapter selected = Array.Find(adapters, n => n.Id == data.Id && n.IP == data.IP);
            var report = new StringBuilder();
            report.AppendLine("# DHCP 工具诊断包").AppendLine();
            report.AppendLine("- 版本：Windows 1.1.0");
            report.AppendLine("- 生成时间：" + Time(DateTime.Now));
            report.AppendLine("- 系统：" + Environment.OSVersion.VersionString +
                (Environment.Is64BitOperatingSystem ? " (64 位)" : " (32 位)"));
            report.AppendLine("- DHCP 状态：" + Value(status));
            report.AppendLine().AppendLine("## 当前配置").AppendLine();
            if (String.IsNullOrEmpty(data.Id) && String.IsNullOrEmpty(data.IP))
                report.AppendLine("- 选中网卡：未选择");
            else
                report.AppendLine("- 选中网卡：" + (selected == null ? "当前不可用" : Value(selected.Name)) +
                    " · " + Value(data.Id) + " · " + Value(data.IP));
            report.AppendLine("- 网卡原始掩码：" + Value(data.OriginalMask));
            report.AppendLine("- 地址池：" + Value(data.Start) + " 至 " + Value(data.End));
            report.AppendLine("- 子网掩码：" + Value(data.Mask));
            report.AppendLine("- 网关：" + Value(data.Gateway, "未下发"));
            report.AppendLine("- DNS：" + Value(data.Dns, "未下发"));
            report.AppendLine("- 租期：" + Value(data.Minutes) + " 分钟");
            report.AppendLine("- 插入网卡时自动启动 DHCP：" + (data.Auto ? "是" : "否"));
            report.AppendLine().AppendLine("## 网卡列表").AppendLine();
            if (adapters.Length == 0) report.AppendLine("- 未发现可用的有线网卡");
            foreach (var n in adapters)
                report.AppendLine("- " + Value(n.Name) + " · " + Value(n.Id) + " · 接口索引 " + n.Index +
                    " · " + (n.Connected ? "已连接" : "未接线") + " · IPv4 " + Value(n.IP) +
                    " · 掩码 " + Value(n.Mask) + " · MAC " + Value(n.Mac) +
                    " · 网关 " + Value(n.Gateway) + " · DNS " + Value(n.Dns));

            report.AppendLine().AppendLine("## 租约").AppendLine();
            if (leases.Length == 0) report.AppendLine("- 暂无租约");
            foreach (var l in leases)
                report.AppendLine("- " + Value(l.IP) + " · MAC " + Value(l.Mac) + " · 分配 " + Time(l.Assigned) +
                    " · 到期 " + Time(l.Expires) + " · 主机名 " + Value(l.HostName) +
                    " · 厂商类标识 " + Value(l.VendorClass));

            report.AppendLine().AppendLine("## IP 探测结果").AppendLine();
            if (devices.Length == 0) report.AppendLine("- 暂无探测结果");
            foreach (var d in devices)
                report.AppendLine("- " + Value(d.IP) + " · MAC " + Value(d.Mac) +
                    " · 来源 " + Value(d.Source) + " · 最近发现 " + Time(d.Seen));

            report.AppendLine().AppendLine("## 运行日志").AppendLine();
            if (log.Length == 0) report.AppendLine("- 暂无日志");
            foreach (var entry in log) report.AppendLine("- " + Value(entry));
            WriteAtomic(path, report.ToString(), true);
        }
    }
}
