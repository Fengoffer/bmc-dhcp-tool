using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Threading;
using System.Threading.Tasks;

namespace DhcpTool
{
    // Discovery is restricted to Ethernet neighbors of the selected adapter.
    // No routable IP packets or service requests are used to identify a neighbor.
    public sealed class Discovery
    {
        static readonly string[] Common = {
            "192.168.0.0", "192.168.1.0", "192.168.2.0", "192.168.100.0",
            "192.168.254.0", "10.10.10.0", "10.0.0.0", "172.16.0.0"
        };
        const uint Mask24 = 0xffffff00;
        readonly IDiscoveryLink link;
        readonly CancellationToken cancel;
        readonly Action<Device> found;
        readonly Action<string> log;
        readonly Action<int, int> progress;

        internal Discovery(IDiscoveryLink link, CancellationToken cancel, Action<Device> found,
            Action<string> log, Action<int, int> progress)
        {
            this.link = link;
            this.cancel = cancel;
            this.found = found;
            this.log = log;
            this.progress = progress;
        }

        public static void Run(Adapter nic, bool active, bool temporaryAddresses, CancellationToken cancel,
            Action<Device> found, Action<string> log, Action<int, int> progress)
        {
            if (cancel.IsCancellationRequested) return;
            if (nic == null || nic.Index <= 0) throw new InvalidOperationException("请先选择有线网卡。");
            var session = new Discovery(new DiscoveryNative(nic), cancel, found, log, progress);
            session.Execute(active, temporaryAddresses);
        }

        // Use host-order numbers for prefix and range arithmetic.
        internal static uint Number(string ip)
        {
            IPAddress address;
            if (!IPAddress.TryParse(ip, out address) || address.AddressFamily != AddressFamily.InterNetwork)
                throw new InvalidOperationException("所选网卡的 IPv4 地址或掩码无效。");
            return (uint)IPAddress.NetworkToHostOrder(BitConverter.ToInt32(address.GetAddressBytes(), 0));
        }

        internal static string Text(uint ip)
        {
            return new IPAddress(BitConverter.GetBytes(IPAddress.HostToNetworkOrder((int)ip))).ToString();
        }

        internal sealed class Local
        {
            internal uint Address, Mask;
            internal bool SelectedAdapter;
            internal uint First { get { return Address & Mask; } }
            internal uint Last { get { return Address | ~Mask; } }
            internal bool Overlaps(uint prefix)
            {
                return First <= prefix + 255 && Last >= prefix;
            }
        }

        internal interface IDiscoveryLink
        {
            Local Selected { get; }
            List<Local> Locals(bool requireConnection);
            IEnumerable<Device> Neighbors();
            Device Resolve(uint source, uint destination);
            IDisposable Temporary(uint address, CancellationToken cancel);
        }

        internal void Execute(bool active, bool temporary)
        {
            try
            {
                cancel.ThrowIfCancellationRequested();
                if (active) FindNeighbors(temporary);
                else Listen();
            }
            catch (OperationCanceledException)
            {
                if (!cancel.IsCancellationRequested) throw;
            }
        }

        void Listen()
        {
            var last = new Dictionary<string, string>();
            do
            {
                var local = link.Locals(false);
                foreach (var device in link.Neighbors())
                {
                    cancel.ThrowIfCancellationRequested();
                    uint ip = Number(device.IP);
                    if (local.Any(a => a.Address == ip)) continue;
                    string previous;
                    if (last.TryGetValue(device.IP, out previous) && previous == device.Mac) continue;
                    last[device.IP] = device.Mac;
                    found(device);
                }
            } while (!cancel.WaitHandle.WaitOne(2000));
        }

        void FindNeighbors(bool temporary)
        {
            uint first = link.Selected.Address & Mask24;
            var prefixes = new List<uint> { first };
            if (temporary) prefixes.AddRange(Common.Select(Number).Where(p => p != first));
            // Count /24 slots, including excluded addresses and skipped prefixes, for monotonic progress.
            int total = prefixes.Count * 254;
            for (int i = 0; i < prefixes.Count; i++)
            {
                cancel.ThrowIfCancellationRequested();
                progress(i * 254, total);
                var local = link.Locals(true);
                uint prefix = prefixes[i];
                string label = Text(prefix) + "/24";
                // A second IP on the selected adapter must not override an
                // overlap with a different adapter when planning extra ranges.
                if (i > 0 && local.Any(a => !a.SelectedAdapter && a.Overlaps(prefix)))
                {
                    log("其他网卡使用 " + label + "，已跳过此网段。");
                    continue;
                }
                var source = i == 0 ? link.Selected :
                    local.FirstOrDefault(a => a.SelectedAdapter && a.Overlaps(prefix));
                if (source != null)
                {
                    log("正在检查直连网段 " + label);
                    CheckPrefix(prefix, source, i * 254, total);
                    continue;
                }

                // Keep at most one provisional /24 alive. If the common .254 is occupied,
                // try .253 instead so a BMC on .254 remains discoverable.
                bool ready = false;
                for (uint host = 254; host >= 253 && !ready; host--)
                {
                    cancel.ThrowIfCancellationRequested();
                    var alias = new Local { Address = prefix + host, Mask = Mask24, SelectedAdapter = true };
                    if (link.Locals(true).Any(a => a.Overlaps(prefix)))
                        throw new InvalidOperationException("网卡配置已变化，已取消临时添加地址。");
                    log("正在临时添加 " + Text(alias.Address) + "/24");
                    using (var lease = link.Temporary(alias.Address, cancel))
                    {
                        if (lease == null) continue;
                        ready = true;
                        CheckPrefix(prefix, alias, i * 254, total);
                    }
                    log("已移除临时地址 " + Text(alias.Address));
                }
                if (!ready) log("临时地址未通过重复地址检测，已跳过 " + label);
            }
            progress(total, total);
        }

        void CheckPrefix(uint prefix, Local source, int offset, int total)
        {
            // Windows neighbor resolution can block. Keep the number of outstanding
            // calls bounded and wait for all of them before releasing the alias.
            const int batchSize = 16;
            var options = new ParallelOptions { MaxDegreeOfParallelism = batchSize, CancellationToken = cancel };
            for (int start = 1; start <= 254; start += batchSize)
            {
                cancel.ThrowIfCancellationRequested();
                var local = link.Locals(true);
                if (!local.Any(a => a.SelectedAdapter && a.Address == source.Address && a.Mask == source.Mask))
                    throw new InvalidOperationException("探测地址已发生变化，请刷新网卡后重试。");
                if (offset != 0 && local.Any(a => !a.SelectedAdapter && a.Overlaps(prefix)))
                    throw new InvalidOperationException("其他网卡开始使用当前探测网段，已停止探测。");
                int count = Math.Min(batchSize, 255 - start);
                var matches = new Device[count];
                try
                {
                    Parallel.For(0, count, options, j => {
                        uint ip = prefix + (uint)(start + j);
                        if (ip <= source.First || ip >= source.Last || ip == source.Address ||
                            local.Any(a => a.Address == ip)) return;
                        matches[j] = link.Resolve(source.Address, ip);
                    });
                }
                catch (AggregateException e)
                {
                    throw new InvalidOperationException("解析直连地址失败，" + e.Flatten().InnerExceptions[0].Message, e);
                }
                cancel.ThrowIfCancellationRequested();
                foreach (var candidate in matches)
                    if (candidate != null) found(candidate);
                progress(offset + start + count - 1, total);
            }
        }
    }
}
