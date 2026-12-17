using Microsoft.Win32;
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Security.Principal;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace DhcpTool
{
    internal sealed partial class Desktop
    {
        internal readonly Window Window;
        readonly string configFile;
        readonly Func<Adapter[]> loadAdapters;
        readonly ObservableCollection<string> logs = new ObservableCollection<string>();
        readonly DispatcherTimer saveTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
        readonly DispatcherTimer refreshTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(700) };
        readonly DispatcherTimer expireTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        Adapter[] adapters = new Adapter[0];
        Lease[] leases = new Lease[0];
        Settings settings;
        DhcpServer service;
        string serviceError;
        bool loading, starting, closing, confirming, ready;
        bool DhcpBusy { get { return service != null; } }
        bool IsAdmin { get; set; }
        Adapter Selected { get { return Get<ComboBox>("Interface").SelectedItem as Adapter; } }
        internal T Get<T>(string name) where T : FrameworkElement { return (T)Window.FindName(name); }
        TextBlock Label(string name) { return Get<TextBlock>(name); }
        TextBox Field(string name) { return Get<TextBox>(name); }
        string Value(string name) { return Field(name).Text.Trim(); }

        internal Desktop() : this(Storage.ConfigFile, Interfaces.Read) { }

        internal Desktop(string file, Func<Adapter[]> read)
        {
            configFile = file;
            loadAdapters = read;
            using (var stream = typeof(Desktop).Assembly.GetManifestResourceStream("Main.xaml"))
                Window = (Window)XamlReader.Load(stream);
            using (var identity = WindowsIdentity.GetCurrent())
                IsAdmin = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);

            Rect work = SystemParameters.WorkArea;
            Window.Height = Math.Min(work.Height - 8, Window.Height);
            Window.Width = Math.Min(work.Width - 8, Window.Width);
            Window.MinHeight = Math.Min(Window.Height, 590);
            Window.MinWidth = Math.Min(Window.Width, 880);
            Window.SizeChanged += delegate {
                double scale = Math.Min(1, Math.Min((Window.ActualWidth - 18) / 1100, (Window.ActualHeight - 40) / 650));
                if (scale > 0) Get<Grid>("Root").LayoutTransform = new ScaleTransform(scale, scale);
            };
            Window.Closing += Closing;
            Window.AddHandler(Button.ClickEvent, new RoutedEventHandler(RowAction));
            Window.PreviewKeyDown += (s,e) => {
                if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.Control) {
                    e.Handled = true;
                    if (!e.IsRepeat) ToggleDhcp();
                }
            };
            Get<ListBox>("Log").ItemsSource = logs;
            Get<RadioButton>("DhcpTab").Checked += delegate { Navigate(false); };
            Get<RadioButton>("DiscoveryTab").Checked += delegate { Navigate(true); };
            Navigate(false);
            Get<Button>("StartService").Click += delegate { ToggleDhcp(); };
            Get<Button>("Reset").Click += delegate { Reset(); };
            Get<Button>("Clear").Click += delegate {
                if (Ask("清空租约记录", "清空应用内保留的租约记录？已发放给设备的地址将在设备侧按原租期到期。"))
                    SetLeases(new Lease[0]);
            };
            Get<Button>("Export").Click += delegate { Export(); };
            Get<Button>("Refresh").Click += delegate { Refresh(true); };
            Get<Button>("Rescan").Click += delegate { Refresh(true); };
            Get<ComboBox>("Interface").SelectionChanged += delegate {
                if (loading || Selected == null || DhcpBusy) return;
                Choose(Selected, false);
                if (!Probing) Get<ComboBox>("DiscoverNic").SelectedItem = Selected;
                Edited();
            };
            Get<CheckBox>("Auto").Click += delegate {
                var check = Get<CheckBox>("Auto");
                if (check.IsChecked == true && (Selected == null || !Confirm(Selected, "重新插入此网卡后自动启动 DHCP")))
                    check.IsChecked = false;
                Edited();
            };
            foreach (string field in new[] { "Start", "End", "Mask", "Gateway", "Dns", "Minutes" })
                Field(field).TextChanged += delegate { if (!loading) Edited(); };
            saveTimer.Tick += delegate { Save(); };
            refreshTimer.Tick += delegate { refreshTimer.Stop(); Refresh(false); };
            expireTimer.Tick += delegate {
                if (!DhcpBusy && leases.Any(l => l.Expires <= DateTime.Now))
                    SetLeases(leases.Where(l => l.Expires > DateTime.Now).ToArray());
            };
            InitProbe();
            try { settings = Storage.Load(configFile); }
            catch (Exception e) { settings = new Settings(); Log("读取配置失败，已使用默认值。" + e.Message); }
            Apply();
            Refresh(false);
            ready = true;
            Window.Loaded += delegate {
                NetworkChange.NetworkAddressChanged += Changed;
                SystemEvents.PowerModeChanged += PowerChanged;
                expireTimer.Start();
            };
        }

        void Navigate(bool discovery)
        {
            foreach (string name in new [] { "DhcpPage", "DhcpTabOn", "DiscoveryTabOff" })
                Get<FrameworkElement>(name).Visibility = discovery ? Visibility.Collapsed : Visibility.Visible;
            foreach (string name in new [] { "DiscoveryPage", "DiscoveryTabOn", "DhcpTabOff" })
                Get<FrameworkElement>(name).Visibility = discovery ? Visibility.Visible : Visibility.Collapsed;
        }

        void Post(Action action)
        {
            if (!Window.Dispatcher.HasShutdownStarted) Window.Dispatcher.BeginInvoke(action);
        }

        void Log(string message)
        {
            logs.Insert(0, DateTime.Now.ToString("HH:mm:ss") + "   " + message);
            if (logs.Count > 40) logs.RemoveAt(logs.Count - 1);
            Label("NoLog").Visibility = Visibility.Collapsed;
        }

        void Apply()
        {
            loading = true;
            Field("Start").Text = settings.Start;
            Field("End").Text = settings.End;
            Field("Mask").Text = settings.Mask;
            Field("Gateway").Text = settings.Gateway;
            Field("Dns").Text = settings.Dns;
            Field("Minutes").Text = settings.Minutes ?? "0";
            Get<CheckBox>("Auto").IsChecked = settings.Auto;
            loading = false;
        }

        void Edited()
        {
            settings.Start = Value("Start");
            settings.End = Value("End");
            settings.Mask = Value("Mask");
            settings.Gateway = Value("Gateway");
            settings.Dns = Value("Dns");
            settings.Minutes = Value("Minutes");
            settings.Auto = Get<CheckBox>("Auto").IsChecked == true;
            serviceError = null;
            UpdateControls();
            saveTimer.Stop();
            saveTimer.Start();
        }

        void Save()
        {
            saveTimer.Stop();
            try { Storage.Save(configFile, settings); }
            catch (Exception e) { Log("无法保存配置，请检查目录写入权限。" + e.Message); }
        }

        void Choose(Adapter nic, bool restore)
        {
            if (!restore)
            {
                settings.Auto = false;
                settings.Start = settings.End = settings.Mask = null;
                settings.Gateway = nic.Gateway;
                settings.Dns = nic.Dns;
                leases = new Lease[0];
                RenderLeases();
            }
            if (!restore || settings.OriginalMask != nic.Mask)
            {
                string[] old = Interfaces.Range(nic.IP, settings.OriginalMask);
                if (!restore || (settings.Start == old[0] && settings.End == old[1]))
                {
                    string[] range = Interfaces.Range(nic.IP, nic.Mask);
                    settings.Start = range[0];
                    settings.End = range[1];
                }
                if (!restore || settings.Mask == settings.OriginalMask) settings.Mask = nic.Mask;
            }
            settings.OriginalMask = nic.Mask;
            settings.Id = nic.Id;
            settings.IP = nic.IP;
            Apply();
        }

        void Changed(object sender, EventArgs e)
        {
            Post(() => {
                if (closing || ActiveProbe) return;
                refreshTimer.Stop();
                refreshTimer.Start();
            });
        }

        void PowerChanged(object sender, PowerModeChangedEventArgs e)
        {
            if (e.Mode == PowerModes.Suspend) Post(() => { StopDhcp(); StopProbe(); });
            if (e.Mode == PowerModes.Resume) Changed(sender, e);
        }

        internal void Refresh(bool manual)
        {
            if (closing || ActiveProbe) return;
            Adapter[] next;
            try { next = loadAdapters(); }
            catch (Exception e) { Log("刷新网络接口失败。" + e.Message); UpdateControls(); return; }
            bool restored = !adapters.Any(a => a.Id == settings.Id);
            var picker = Get<ComboBox>("Interface");
            var other = Get<ComboBox>("DiscoverNic");
            var old = other.SelectedItem as Adapter;
            var current = Selected;
            var match = next.FirstOrDefault(a => a.Id == settings.Id && a.IP == settings.IP);
            bool auto = match != null && restored && ready && settings.Auto && !manual &&
                match.Mask == settings.OriginalMask && !confirming;
            adapters = next;
            if (!DhcpBusy)
            {
                Adapter choice = match ?? (String.IsNullOrEmpty(settings.Id) ? next.FirstOrDefault() : null);
                loading = true;
                picker.ItemsSource = adapters;
                picker.SelectedItem = choice;
                picker.Tag = next.Length == 0 ? "未检测到有线网卡" : "等待上次网卡，或选择其他接口";
                loading = false;
                if (choice != null) Choose(choice, match != null);
                if (current != null && (choice == null || !choice.Connected) && settings.Minutes == "0")
                    SetLeases(new Lease[0]);
            }
            if (!Probing)
            {
                other.ItemsSource = adapters;
                other.SelectedItem = next.FirstOrDefault(a => old != null && a.Id == old.Id && a.IP == old.IP)
                    ?? match ?? next.FirstOrDefault();
            }
            if (manual) Log("已刷新网络接口，可选 IPv4 地址 " + adapters.Length + " 个");
            UpdateControls();
            if (auto && !DhcpBusy) StartDhcp(true);
        }

        void Reset()
        {
            if (DhcpBusy || !Ask("重置配置", "恢复默认网络接口、地址池和租期设置？")) return;
            settings = new Settings();
            serviceError = null;
            Apply();
            SetLeases(new Lease[0]);
            Refresh(false);
            Save();
            Log("已恢复默认配置");
        }

        internal Pool Configuration()
        {
            if (Selected == null) throw new ArgumentException(adapters.Length == 0 ?
                "未找到已配置 IPv4 的有线网卡" : "请选择要使用的有线网卡");
            int minutes;
            if (!int.TryParse(Value("Minutes"), out minutes))
                throw new ArgumentException("请输入 0 至 10080 之间的整数租期");
            var pool = new Pool {
                Nic = Selected, Start = Value("Start"), End = Value("End"), Mask = Value("Mask"),
                Gateway = Value("Gateway"), Minutes = minutes,
                Dns = Value("Dns").Split(new[] { ',', '，', ' ', '\t', ';', '；' }, StringSplitOptions.RemoveEmptyEntries)
            };
            DhcpServer.Validate(pool);
            return pool;
        }

        static readonly Brush Green = new SolidColorBrush(Color.FromRgb(44, 179, 91));
        static readonly Brush Red = new SolidColorBrush(Color.FromRgb(227, 65, 64));
        static readonly Brush Orange = new SolidColorBrush(Color.FromRgb(185, 104, 8));

        void Step(int i, Brush brush, string detail)
        {
            Get<Ellipse>("Dot" + i).Fill = brush;
            Label("Step" + i).Text = detail;
        }

        void UpdateControls()
        {
            string range;
            bool valid;
            try
            {
                Pool p = Configuration();
                range = "可分配范围  " + p.Start + " – " + p.End;
                valid = true;
            }
            catch (ArgumentException e) { range = e.Message; valid = false; }
            bool idle = !DhcpBusy, running = DhcpBusy && !starting;
            bool error = serviceError != null;
            var primary = Get<Button>("StartService");
            primary.IsEnabled = !starting && !ActiveProbe;
            primary.Content = starting ? "启动中…" : running ? "停止 DHCP" : "启动 DHCP";
            primary.Background = running ? Red : new SolidColorBrush(Color.FromRgb(51,119,246));
            Label("ServiceState").Text = starting ? "启动中" : running ? "运行中" : error ? "错误" : "未运行";
            Get<Ellipse>("ServiceDot").Fill = starting ? Orange : running ? Green : error ? Red : Brushes.Gray;
            Get<StackPanel>("Fields").IsEnabled = Field("Minutes").IsEnabled = idle && !ActiveProbe;
            Get<CheckBox>("Auto").IsEnabled = idle && !ActiveProbe && (Selected != null || settings.Auto);
            Get<Button>("Refresh").IsEnabled = Get<Button>("Reset").IsEnabled = idle && !ActiveProbe;
            Get<Button>("Clear").IsEnabled = idle && leases.Length > 0;
            Get<Button>("Clear").ToolTip = idle ? "清空保留的租约记录" : "请先停止 DHCP";
            Label("ChipHost").Text = Selected == null ? "未选择" : Selected.IP;
            Label("ChipCheck").Text = running ? "启动前检查通过" : error ? "启动失败" :
                Selected == null ? "启动前检查待进行" : valid ? "配置通过" : "请检查配置";
            Label("ValidationText").Text = serviceError ?? range;
            Label("ValidationText").Foreground = error || (!valid && Selected != null) ? Orange : Brushes.DimGray;
            Label("ChipCount").Text = leases.Length + " 台";
            Label("LeaseCount").Text = leases.Length + " 台设备";
            Step(0, Selected == null ? Red : Green, Selected == null ?
                "请选择连接 BMC 管理口的有线网卡" : Selected.ToString());
            Step(1, valid ? Green : Selected == null ? Brushes.Gray : Orange, range);
            Step(2, running ? Green : error ? Red : Brushes.Gray, serviceError ??
                (starting ? "正在启动 DHCP 服务" : running ? "DHCP 服务正在运行" : "点击启动 DHCP 后等待 BMC 获取地址"));
            Step(3, leases.Length == 0 ? Brushes.Gray : Green,
                leases.Length == 0 ? "等待 BMC 发送 DHCP 请求" : "已分配 " + leases.Length + " 个地址");
            Step(4, leases.Length == 0 ? Brushes.Gray : Green, leases.Length == 0 ?
                "分配到地址后点击表格里的“打开”" : "可打开 " + leases[0].IP);
            UpdateProbe();
        }

        internal void SetLeases(Lease[] records)
        {
            leases = records;
            RenderLeases();
            UpdateControls();
        }

        void RenderLeases()
        {
            Get<DataGrid>("Leases").ItemsSource = leases.Select(l => new Row(l)).ToArray();
            Get<Border>("Empty").Visibility = leases.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            Get<DataGrid>("Leases").Visibility = leases.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        }

        bool Ask(string title, string message)
        {
            if (confirming) return false;
            confirming = true;
            try { return MessageBox.Show(Window, message, title, MessageBoxButton.YesNo,
                MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes; }
            finally { confirming = false; }
        }

        bool Confirm(Adapter nic, string action)
        {
            return Ask("确认隔离维护链路", "网络接口   " + nic + "\n\n请确认此网卡仅连接 BMC 管理口或隔离交换机，"
                + "与办公网、生产网和其他 DHCP 服务隔离。\n\n是否继续" + action + "？");
        }

        void ToggleDhcp()
        {
            if (starting || ActiveProbe || closing) return;
            if (DhcpBusy) StopDhcp(); else StartDhcp(false);
        }

        async void StartDhcp(bool automatic)
        {
            if (DhcpBusy || closing || ActiveProbe || confirming) return;
            Pool pool;
            try { pool = Configuration(); }
            catch (ArgumentException e) { Fail(e.Message); return; }
            if (!automatic && !Confirm(pool.Nic, "启动 DHCP")) return;
            if (closing || DhcpBusy || ActiveProbe || Selected == null || Selected.Id != pool.Nic.Id ||
                Selected.Index != pool.Nic.Index || Selected.IP != pool.Nic.IP || Selected.Mask != pool.Nic.Mask) return;
            Save();
            serviceError = null;
            var server = service = new DhcpServer();
            starting = true;
            UpdateControls();
            var retained = leases;
            Log((automatic ? "检测到指定网卡，自动启动 DHCP" : "正在启动 DHCP") + " · " + pool.Nic);
            try
            {
                await Task.Run(() => server.Start(pool,
                    line => Post(() => { if (service == server) Log(line); }),
                    data => Post(() => { if (service == server) SetLeases(data); }),
                    reason => Post(() => { if (service == server) Fail(reason); }), retained));
                if (server != service) return;
                starting = false;
                Log("DHCP 已启动，正在监听 UDP 67");
                UpdateControls();
            }
            catch (Exception e) { if (service == server) Fail(e.Message); }
        }

        void Fail(string message)
        {
            StopDhcp();
            serviceError = message;
            Log("启动或运行 DHCP 失败。" + message);
            UpdateControls();
        }

        void StopDhcp()
        {
            if (!DhcpBusy) return;
            service.Dispose();
            service = null;
            starting = false;
            Log("DHCP 已停止");
            UpdateControls();
            if (!closing) Refresh(true);
        }

        void RowAction(object sender, RoutedEventArgs e)
        {
            var button = e.OriginalSource as Button;
            if (button == null) return;
            var row = button.DataContext as Row;
            if (row == null) return;
            IPAddress ip;
            if (!IPAddress.TryParse(row.IP, out ip) || ip.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork)
                return;
            try
            {
                if ((string)button.Tag == "CopyIP")
                {
                    Clipboard.SetText(ip.ToString());
                    Log("已复制 " + ip);
                }
                if ((string)button.Tag == "OpenIP")
                {
                    string scheme = (Keyboard.Modifiers & ModifierKeys.Shift) == 0 ? "http" : "https";
                    Process.Start(new ProcessStartInfo(scheme + "://" + ip + "/") { UseShellExecute = true });
                }
            }
            catch (Exception ex) { MessageBox.Show(Window, ex.Message, "操作失败"); }
        }

        void Export()
        {
            var dialog = new SaveFileDialog { Title = "导出诊断包", Filter = "Markdown 文件 (*.md)|*.md",
                FileName = "DHCP-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + ".md" };
            if (dialog.ShowDialog(Window) != true) return;
            try
            {
                Storage.Export(dialog.FileName, settings, adapters, leases, Found, logs.ToArray(),
                    Label("ServiceState").Text + " · " + Label("ValidationText").Text);
                Log("诊断包已保存至 " + dialog.FileName);
            }
            catch (Exception e) { MessageBox.Show(Window, e.Message, "导出失败"); }
        }

        void ProbeEnded()
        {
            if (closing) Window.Close();
            else Refresh(false);
        }

        void Closing(object sender, CancelEventArgs e)
        {
            closing = true;
            NetworkChange.NetworkAddressChanged -= Changed;
            SystemEvents.PowerModeChanged -= PowerChanged;
            refreshTimer.Stop();
            expireTimer.Stop();
            if (saveTimer.IsEnabled) Save();
            StopDhcp();
            if (Probing)
            {
                e.Cancel = true;
                StopProbe();
                Window.IsEnabled = false;
                Window.Title = "DHCP 工具 · 正在清理探测地址…";
            }
        }
    }
}
