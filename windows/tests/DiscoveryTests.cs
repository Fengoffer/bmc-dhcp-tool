using System;
using System.Collections.Generic;
using System.Linq;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Threading;

namespace DhcpTool
{
    // Offline fixtures only. Tests never call native address or neighbor APIs.
    public static class DiscoveryTests
    {
        static void Check(bool passed, string name)
        {
            if (!passed) throw new Exception("Discovery test failed: " + name);
        }

        public static void Run()
        {
            Check(Discovery.Number("192.168.8.1") == 0xc0a80801, "host order");
            Check(Discovery.Text(0xc0a80801) == "192.168.8.1", "IPv4 text");
            CheckNativeRows();
            CheckNativeLayout();
            CheckAliasOwnership();
            Check(DiscoveryNative.Wired(NetworkInterfaceType.Ethernet) &&
                !DiscoveryNative.Wired(NetworkInterfaceType.Wireless80211) &&
                !DiscoveryNative.Wired(NetworkInterfaceType.Loopback), "wired only");

            var single = new FakeLink();
            single.Local.Add(Local("192.168.8.50", "255.255.255.0", true));
            single.Run(true, false);
            Check(single.Added.Count == 0 && single.Resolved.Count == 252, "selected subnet only");
            Check(!single.Resolved.Contains("192.168.8.50") && !single.Resolved.Contains("192.168.8.1"), "exclude local IPs");
            Check(single.Results.Single().IP == "192.168.8.100" && single.Percent == 100, "results and progress");

            var narrow = new FakeLink();
            narrow.Selected.Mask = Discovery.Number("255.255.255.252");
            narrow.Run(true, false);
            Check(narrow.Resolved.Single() == "192.168.8.2", "respect actual subnet mask");

            var many = new FakeLink();
            many.Local.Add(Local("10.0.1.10", "255.255.0.0", false));
            many.Local.Add(Local("192.168.1.100", "255.255.255.0", true));
            many.Occupied.Add("192.168.0.254");
            many.Run(true, true);
            Check(many.Added.Count == 6 && many.Added.SequenceEqual(many.Removed), "rollback every temporary address");
            Check(many.Added[0] == "192.168.0.253" && many.Resolved.Contains("192.168.0.254"), "occupied alias fallback");
            Check(!many.Resolved.Any(ip => ip.StartsWith("10.0.0.")), "skip overlapping adapter");
            Check(!many.Added.Any(ip => ip.StartsWith("192.168.1.")), "reuse existing address");
            Check(many.Resolved.Count < 4096 && many.Percent == 100, "bounded scope");

            var stopped = new FakeLink { CancelOnAlias = true };
            stopped.Run(true, true);
            Check(stopped.Added.Count == 1 && stopped.Added.SequenceEqual(stopped.Removed), "cancel cleanup");

            var failed = new FakeLink { ErrorOnAlias = true };
            bool threw = false;
            try { failed.Run(true, true); }
            catch (InvalidOperationException) { threw = true; }
            Check(threw && failed.Added.Count == 1 && failed.Added.SequenceEqual(failed.Removed), "error cleanup");

            var changed = new FakeLink { ChangeOnAlias = true };
            threw = false;
            try { changed.Run(true, true); }
            catch (InvalidOperationException) { threw = true; }
            Check(threw && changed.Removed.Count == 1 && changed.Resolved.Count == 253, "stop on new route overlap");

            var passive = new FakeLink();
            passive.Run(false, true);
            Check(passive.Resolved.Count == 0 && passive.Added.Count == 0, "passive mode never sends or adds");
            Check(passive.Results.Count == 1 && passive.Results[0].IP == "192.168.8.222", "passive dedupe and local filtering");
        }

        static void CheckNativeLayout()
        {
            Check(Marshal.SizeOf(typeof(DiscoveryNative.Neighbor)) == 88 &&
                Marshal.SizeOf(typeof(DiscoveryNative.UnicastRow)) == 80 &&
                Marshal.SizeOf(typeof(DiscoveryNative.Address)) == 28, "IP Helper x64 sizes");
            Check(Marshal.OffsetOf(typeof(DiscoveryNative.UnicastRow), "Valid").ToInt32() == 52 &&
                Marshal.OffsetOf(typeof(DiscoveryNative.UnicastRow), "Prefix").ToInt32() == 60 &&
                Marshal.OffsetOf(typeof(DiscoveryNative.UnicastRow), "DadState").ToInt32() == 64 &&
                Marshal.OffsetOf(typeof(DiscoveryNative.UnicastRow), "Created").ToInt32() == 72, "unicast field offsets");

            // Synthetic MIB_IPNET_TABLE2. Row 1 has the right index and wrong LUID,
            // row 2 the reverse; only the third is from the selected adapter.
            var bytes = new byte[8 + 3 * 88];
            bytes[0] = 3;
            for (int i = 0; i < 3; i++)
            {
                int offset = 8 + i * 88;
                bytes[offset] = 2;
                bytes[offset + 4] = 192;
                bytes[offset + 5] = 168;
                bytes[offset + 6] = 8;
                bytes[offset + 7] = (byte)(i + 100);
                bytes[offset + 28] = (byte)(i == 1 ? 2 : 1);
                bytes[offset + 32] = (byte)(i == 0 ? 4 : 5);
                bytes[offset + 40] = 0x02;
                bytes[offset + 45] = 0xab;
                bytes[offset + 72] = 6;
                bytes[offset + 76] = 5;
            }
            IntPtr ptr = Marshal.AllocHGlobal(bytes.Length);
            try
            {
                Marshal.Copy(bytes, 0, ptr, bytes.Length);
                var result = DiscoveryNative.ReadTable(ptr, 5, 1).Single();
                Check(result.IP == "192.168.8.102" && result.Mac == "02:00:00:00:00:AB", "adapter identity and table padding");
            }
            finally { Marshal.FreeHGlobal(ptr); }
        }

        static void CheckAliasOwnership()
        {
            var row = new DiscoveryNative.UnicastRow {
                Luid = 42, Index = 2, Prefix = 24, Address = new DiscoveryNative.Address(Discovery.Number("192.168.1.254")),
                Valid = 300, SkipAsSource = 1, DadState = 4, Created = 5
            };
            int deleted = 0;
            int deleteStatus = 0;
            DiscoveryNative.TemporaryAddress.AddressCall read = (ref DiscoveryNative.UnicastRow value) => {
                value = row;
                return 0;
            };
            DiscoveryNative.TemporaryAddress.AddressCall remove = (ref DiscoveryNative.UnicastRow value) => {
                deleted++;
                return deleteStatus;
            };
            var lease = DiscoveryNative.TemporaryAddress.WaitForAddress(row, CancellationToken.None, read, remove);
            row.Valid = 298;
            lease.Dispose();
            lease.Dispose();
            Check(deleted == 1, "idempotent alias cleanup");
            lease = DiscoveryNative.TemporaryAddress.WaitForAddress(row, CancellationToken.None, read, remove);
            row.Created++;
            lease.Dispose();
            Check(deleted == 1, "preserve replacement IP");
            row.DadState = 2;
            lease = DiscoveryNative.TemporaryAddress.WaitForAddress(row, CancellationToken.None, read, remove);
            Check(lease == null && deleted == 2, "DAD conflict cleanup");
            row.DadState = 1;
            bool canceled = false;
            try { DiscoveryNative.TemporaryAddress.WaitForAddress(row, new CancellationToken(true), read, remove); }
            catch (OperationCanceledException) { canceled = true; }
            Check(canceled && deleted == 3, "cancellation while waiting for DAD");
            row.DadState = 4;
            deleteStatus = 5;
            bool reported = false;
            lease = DiscoveryNative.TemporaryAddress.WaitForAddress(row, CancellationToken.None, read, remove);
            try { lease.Dispose(); }
            catch (InvalidOperationException e) { reported = e.Message.Contains("192.168.1.254"); }
            Check(reported && deleted == 4, "cleanup errors identify address");
        }

        static void CheckNativeRows()
        {
            var row = new DiscoveryNative.Neighbor {
                Address = new DiscoveryNative.Address(Discovery.Number("192.168.8.100")),
                Length = 6, State = 5, Mac = 0x554433221100UL
            };
            var result = DiscoveryNative.FromRow(row, false);
            Check(result.IP == "192.168.8.100" && result.Mac == "00:11:22:33:44:55" &&
                result.Source == "被动 ARP", "native byte order");
            Check(DiscoveryNative.FromRow(row, true).Source == "主动 ARP", "active evidence");
            row.State = 1;
            Check(DiscoveryNative.FromRow(row, false) == null, "incomplete neighbor");
            row.State = 5;
            row.Flags = 2;
            Check(DiscoveryNative.FromRow(row, false) == null, "unreachable neighbor");
            row.Flags = 0;
            row.Mac = 0x554433221101UL;
            Check(DiscoveryNative.FromRow(row, false) == null, "multicast MAC");
            row.Mac = 0x554433221100UL;
            row.Address = new DiscoveryNative.Address(Discovery.Number("255.255.255.255"));
            Check(DiscoveryNative.FromRow(row, true) == null, "broadcast");
        }

        static Discovery.Local Local(string ip, string mask, bool selected)
        {
            return new Discovery.Local { Address = Discovery.Number(ip), Mask = Discovery.Number(mask), SelectedAdapter = selected };
        }

        sealed class FakeLink : Discovery.IDiscoveryLink
        {
            internal readonly List<Discovery.Local> Local = new List<Discovery.Local>();
            internal readonly List<string> Occupied = new List<string>(), Added = new List<string>(), Removed = new List<string>();
            internal readonly HashSet<string> Resolved = new HashSet<string>();
            internal readonly List<Device> Results = new List<Device>();
            readonly CancellationTokenSource stop = new CancellationTokenSource();
            internal bool CancelOnAlias, ErrorOnAlias, ChangeOnAlias;
            internal int Percent;
            public Discovery.Local Selected { get { return Local[0]; } }

            internal FakeLink()
            {
                Local.Add(DiscoveryTests.Local("192.168.8.1", "255.255.255.0", true));
            }
            internal void Run(bool active, bool temporary)
            {
                new Discovery(this, stop.Token, Results.Add, message => {}, (n, total) => {
                    Check(total > 0 && n * 100 / total >= Percent && n <= total, "monotone progress");
                    Percent = n * 100 / total;
                }).Execute(active, temporary);
            }
            public List<Discovery.Local> Locals(bool requireConnection) { return new List<Discovery.Local>(Local); }
            public IEnumerable<Device> Neighbors()
            {
                yield return new Device { IP = "192.168.8.1", Mac = "12:34:56:78:90:00" };
                yield return new Device { IP = "192.168.8.222", Mac = "12:34:56:78:90:01" };
                yield return new Device { IP = "192.168.8.222", Mac = "12:34:56:78:90:01" };
                stop.Cancel();
            }
            public Device Resolve(uint src, uint dst)
            {
                if (ErrorOnAlias && Added.Count != 0) throw new InvalidOperationException("offline failure");
                var from = Local.First(l => l.Address == src && l.SelectedAdapter);
                Check(dst > from.First && dst < from.Last && src != dst, "link scope");
                string ip = Discovery.Text(dst);
                lock (Resolved) Check(Resolved.Add(ip), "duplicate target");
                return ip == "192.168.8.100" ? new Device { IP = ip } : null;
            }
            public IDisposable Temporary(uint address, CancellationToken cancel)
            {
                string ip = Discovery.Text(address);
                if (Occupied.Contains(ip)) return null;
                Check(Added.Count == Removed.Count, "only one temporary IP");
                Added.Add(ip);
                var alias = DiscoveryTests.Local(ip, "255.255.255.0", true);
                Local.Add(alias);
                if (CancelOnAlias) stop.Cancel();
                if (ChangeOnAlias) Local.Add(DiscoveryTests.Local("192.168.0.8", "255.255.255.0", false));
                return new Cleanup { Remove = () => { Local.Remove(alias); Removed.Add(ip); } };
            }
            sealed class Cleanup : IDisposable
            {
                internal Action Remove;
                public void Dispose() { Remove(); }
            }
        }
    }
}
