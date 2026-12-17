using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace DhcpTool
{
    internal sealed partial class Desktop
    {
        readonly SortedList<uint, Device> probeDevices = new SortedList<uint, Device>();
        readonly ObservableCollection<Row> probeRows = new ObservableCollection<Row>();
        CancellationTokenSource probeCancellation;
        string probeError;

        bool Probing { get { return probeCancellation != null; } }
        bool ActiveProbe { get; set; }
        Device[] Found { get { return probeDevices.Values.ToArray(); } }

        void InitProbe()
        {
            Get<DataGrid>("Devices").ItemsSource = probeRows;
            Get<Button>("Discover").Click += delegate { if (Probing) StopProbe(); else StartProbe(); };
            Get<RadioButton>("Active").Checked += delegate { ChangeProbeMode(); };
            Get<RadioButton>("Passive").Checked += delegate { ChangeProbeMode(); };
            Get<CheckBox>("Temporary").Click += delegate { probeError = null; UpdateProbe(); };
            Get<ComboBox>("DiscoverNic").SelectionChanged += delegate { UpdateProbe(); };
            ChangeProbeMode();
        }

        void ChangeProbeMode()
        {
            probeError = null;
            bool active = Get<RadioButton>("Active").IsChecked == true;
            Get<Viewbox>("ActiveIcon").Visibility = active ? Visibility.Visible : Visibility.Collapsed;
            Get<Viewbox>("PassiveIcon").Visibility = active ? Visibility.Collapsed : Visibility.Visible;
            Get<CheckBox>("Temporary").Visibility = active ? Visibility.Visible : Visibility.Collapsed;
            Get<TextBlock>("Footer").Text = active
                ? "主动扫描仅检查所选有线网卡的直连地址。勾选临时地址后还会检查常见 BMC 网段，完成或停止后自动移除临时地址。请仅在隔离维护链路上使用。"
                : "被动监听每 2 秒读取所选网卡的 ARP 邻居表，不发送请求，也不修改网卡地址。请让 BMC 与本机通信以产生线索。";
            UpdateProbe();
        }

        void UpdateProbe()
        {
            bool active = Get<RadioButton>("Active").IsChecked == true;
            var temporary = Get<CheckBox>("Temporary");
            var nic = Get<ComboBox>("DiscoverNic");
            var button = Get<Button>("Discover");
            bool stopping = Probing && probeCancellation.IsCancellationRequested;
            bool needAdmin = active && temporary.IsChecked == true && !IsAdmin;
            bool blocked = active && DhcpBusy;
            nic.IsEnabled = temporary.IsEnabled = Get<Button>("Rescan").IsEnabled = !Probing;
            Get<RadioButton>("Active").IsEnabled = Get<RadioButton>("Passive").IsEnabled = !Probing;
            button.Content = stopping ? "正在停止…" : Probing ? "停止探测" : active ? "开始主动扫描" : "开始被动监听";
            button.IsEnabled = Probing ? !stopping : nic.SelectedItem is Adapter && !blocked && !needAdmin;
            var message = Get<TextBlock>("DiscoverMessage");
            message.Text = probeError ?? (blocked ? "DHCP 正在运行，请先停止服务或切换到被动监听。" :
                needAdmin ? "临时添加地址需要管理员权限。取消勾选可检查当前网段。" : "");
            message.Foreground = probeError == null ? Brushes.DarkGoldenrod : Brushes.Firebrick;
            message.Visibility = message.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            var state = Get<TextBlock>("DiscoverState");
            state.Text = stopping ? "正在停止" : Probing ? "运行中" : probeError == null ? "未运行" : "异常";
            state.Foreground = stopping ? Brushes.DarkGoldenrod : Probing ? Brushes.SeaGreen :
                probeError == null ? Brushes.Gray : Brushes.Firebrick;
        }

        internal void ShowDevice(Device d)
        {
            uint key = Discovery.Number(d.IP);
            Device previous;
            if (probeDevices.TryGetValue(key, out previous))
            {
                if (d.Seen < previous.Seen) return;
                probeDevices[key] = d;
                probeRows[probeDevices.IndexOfKey(key)] = new Row(d);
            }
            else
            {
                probeDevices.Add(key, d);
                probeRows.Insert(probeDevices.IndexOfKey(key), new Row(d));
            }
            if (Probing && !ActiveProbe)
                Get<TextBlock>("Progress").Text = "已发现 " + probeRows.Count + " 个被动线索";
        }

        void StartProbe()
        {
            var nic = Get<ComboBox>("DiscoverNic").SelectedItem as Adapter;
            bool active = Get<RadioButton>("Active").IsChecked == true;
            bool temporary = active && Get<CheckBox>("Temporary").IsChecked == true;
            if (Probing || nic == null || (temporary && !IsAdmin) || (active && DhcpBusy)) return;
            if (active && !Confirm(nic, temporary ? "主动扫描并临时添加常见 BMC 网段地址" : "主动扫描")) return;
            var current = Get<ComboBox>("DiscoverNic").SelectedItem as Adapter;
            if (Probing || (active && DhcpBusy) || current == null || nic.Id != current.Id ||
                nic.Index != current.Index || nic.IP != current.IP || nic.Mask != current.Mask) return;
            probeError = null;
            probeDevices.Clear();
            probeRows.Clear();
            ActiveProbe = active;
            var run = probeCancellation = new CancellationTokenSource();
            var progress = Get<TextBlock>("Progress");
            progress.Text = active ? "正在准备主动扫描" : "正在被动监听 ARP 线索";
            Log(progress.Text + " · " + nic.Name);
            UpdateControls();

            // Keep the run alive until all native calls and address cleanup have
            // returned. Ignore queued callbacks from stopped or replaced runs.
            Action<Action> report = callback => Post(() => {
                if (run == probeCancellation && !run.IsCancellationRequested) callback();
            });
            Task.Run(() => {
                string error = null;
                try
                {
                    Discovery.Run(nic, active, temporary, run.Token,
                        d => report(() => ShowDevice(d)), text => report(() => Log(text)),
                        (n, total) => report(() => progress.Text = "正在扫描 " + (100 * n / total) +
                            "%  ·  已发现 " + probeRows.Count + " 个候选地址"));
                }
                catch (Exception ex) { error = ex.Message; }
                finally { Post(() => FinishProbe(run, error)); }
            });
        }

        void StopProbe()
        {
            if (!Probing || probeCancellation.IsCancellationRequested) return;
            probeCancellation.Cancel();
            Get<TextBlock>("Progress").Text = "正在停止探测并清理";
            UpdateProbe();
        }

        void FinishProbe(CancellationTokenSource run, string error)
        {
            bool stopped = run.IsCancellationRequested;
            run.Dispose();
            if (run != probeCancellation) return;
            probeCancellation = null;
            ActiveProbe = false;
            probeError = error;
            string result = error != null ? "探测失败" : stopped ? "已停止探测" :
                probeRows.Count == 0 ? "未发现候选地址" : "探测完成，已发现 " + probeRows.Count + " 个候选地址";
            Get<TextBlock>("Progress").Text = result;
            Log(error == null ? result : result + "，" + error);
            UpdateControls();
            ProbeEnded();
        }
    }
}
