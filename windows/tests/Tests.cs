using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace DhcpTool
{
    internal static class Tests
    {
        static void Assert(bool passed, string message)
        {
            if (!passed) throw new InvalidOperationException(message);
        }

        static void Render(Desktop ui, string name, int w, int h)
        {
            var root = ui.Get<Grid>("Root");
            root.Measure(new Size(w,h));
            root.Arrange(new Rect(0,0,w,h));
            root.UpdateLayout();
            Dispatcher.CurrentDispatcher.Invoke(DispatcherPriority.ApplicationIdle, new Action(() => {}));
            root.UpdateLayout();
            var image = new RenderTargetBitmap(w, h, 96, 96, PixelFormats.Pbgra32);
            image.Render(root);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(image));
            using (var s = File.Create(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, name + ".png"))) encoder.Save(s);
        }

        static void InterfaceTest(string path)
        {
            var nic = new Adapter { Id = "offline-usb", Index = 7, Name = "USB 以太网", IP = "192.168.8.1",
                Mask = "255.255.255.0", Mac = "02:00:00:00:00:01", Gateway = "", Dns = "", Connected = true };
            var items = new Adapter[0];
            var ui = new Desktop(path, () => items);
            Assert(!ui.Get<Button>("Discover").IsEnabled, "Missing NIC detected");
            Render(ui,"Windows-DHCP",1162,790);
            items = new[] { nic };
            ui.Refresh(false);
            Assert(ui.Configuration().Start == "192.168.8.2", "Pool default");
            Assert(ui.Get<Button>("Discover").IsEnabled, "NIC not available");
            ui.Get<TextBox>("Start").Text = "192.168.8.1";
            Assert(ui.Get<TextBlock>("ChipCheck").Text == "请检查配置", "Pool validation");
            ui.Get<TextBox>("Start").Text = "192.168.8.50";
            ui.Get<TextBox>("Minutes").Text = "5";
            ui.Get<TextBox>("Dns").Text = "192.168.8.1， 192.168.8.254";
            Assert(ui.Configuration().Dns.Length == 2, "DNS parsing");
            ui.Get<Button>("Refresh").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Assert(ui.Configuration().Start == "192.168.8.50", "Refresh lost configuration");
            ui.SetLeases(new [] { new Lease { IP = "192.168.8.50", Mac = "D0:43:1E:12:34:56",
                HostName = "idrac-1234", VendorClass = "iDRAC", Assigned = DateTime.Today.AddHours(14),
                Expires = DateTime.Now.AddMinutes(5) } });
            Assert(ui.Get<DataGrid>("Leases").Items.Count == 1 && ui.Get<Button>("Clear").IsEnabled, "Lease table");
            Render(ui,"Windows-Leases",1162,790);
            ui.Get<RadioButton>("DiscoveryTab").IsChecked = true;
            Assert(ui.Get<Grid>("DhcpPage").Visibility == Visibility.Collapsed, "Navigation");
            Render(ui,"Windows-Discovery",1162,790);
            ui.Get<RadioButton>("Passive").IsChecked = true;
            Assert((string)ui.Get<Button>("Discover").Content == "开始被动监听", "Passive mode");
            ui.ShowDevice(new Device { IP="192.168.8.51", Mac="04:A9:59:12:34:56", Source="被动 ARP", Seen=DateTime.Today.AddHours(14) });
            ui.ShowDevice(new Device { IP="192.168.8.51", Mac="04:A9:59:12:34:56", Source="主动 ARP", Seen=DateTime.Today.AddHours(15) });
            Assert(ui.Get<DataGrid>("Devices").Items.Count == 1, "Device deduplication");
            Render(ui,"Windows-Devices",1100,650);
            ui.Get<RadioButton>("DhcpTab").IsChecked = true;
            items = new Adapter[0];
            ui.Refresh(false);
            Assert(ui.Get<TextBox>("Start").Text == "192.168.8.50", "Preserve detached configuration");
            ui.Window.Close();
            Assert(Storage.Load(path).Start == "192.168.8.50", "Save on close");
            var next = new Desktop(path, () => new [] {nic});
            Assert(next.Configuration().Minutes == 5 && next.Configuration().Start == "192.168.8.50", "Restore");
            next.Window.Close();
        }

        [STAThread]
        static int Main()
        {
            string path = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".json");
            try
            {
                DhcpTests.Run(); Console.WriteLine("PASS DHCP protocol, leases and loopback transport");
                DiscoveryTests.Run(); Console.WriteLine("PASS discovery and cleanup");
                InterfacesTests.Run(); Console.WriteLine("PASS adapters and default pools");
                StorageTests.Run(); Console.WriteLine("PASS configuration and diagnostics");
                RowTests.Run(); Console.WriteLine("PASS vendor and BMC identification");
                new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                InterfaceTest(path); Console.WriteLine("PASS both desktop views, validation, results and restore");
                return 0;
            }
            catch (Exception e) { Console.Error.WriteLine(e.ToString()); return 1; }
            finally { if (File.Exists(path)) File.Delete(path); }
        }
    }
}
