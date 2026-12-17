using System;
using System.Reflection;
using System.Windows;
using System.Threading;
using System.Runtime.Versioning;

[assembly: AssemblyTitle("DHCP 工具")]
[assembly: AssemblyDescription("BMC 直连地址分配与发现 · Windows 移植版")]
[assembly: AssemblyProduct("DHCP 工具 (BMC)")]
[assembly: AssemblyCopyright("Copyright (c) 2026 DHCP 工具项目版权所有者")]
[assembly: AssemblyVersion("1.1.0.0")]
[assembly: AssemblyFileVersion("1.1.0.0")]
[assembly: TargetFramework(".NETFramework,Version=v4.8")]

namespace DhcpTool
{
    internal static class Program
    {
        [STAThread]
        static int Main()
        {
            bool first;
            using (var singleton = new Mutex(true, @"Local\BmcDhcpTool.Windows.Desktop.v1", out first))
            {
                if (!first)
                {
                    MessageBox.Show("DHCP 工具已在运行，请先退出已打开的窗口。", "DHCP 工具");
                    return 1;
                }
                try
                {
                    var app = new Application();
                    var ui = new Desktop();
                    return app.Run(ui.Window);
                }
                catch (Exception e)
                {
                    MessageBox.Show("无法运行 DHCP 工具。\n" + e.GetBaseException().Message,
                        "DHCP 工具", MessageBoxButton.OK, MessageBoxImage.Error);
                    return 2;
                }
                finally { singleton.ReleaseMutex(); }
            }
        }
    }
}
