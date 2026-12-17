using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Threading;

namespace DhcpTool
{
    // IP Helper's IPv4 neighbor APIs operate on a specific link, even when other
    // adapters have a gateway or share a local prefix. Pin both LUID and source.
    internal sealed class DiscoveryNative : Discovery.IDiscoveryLink
    {
        readonly Guid id;
        readonly int index;
        readonly ulong luid;
        public Discovery.Local Selected { get; private set; }

        internal DiscoveryNative(Adapter nic)
        {
            index = nic.Index;
            Selected = new Discovery.Local { Address = Discovery.Number(nic.IP), Mask = Discovery.Number(nic.Mask), SelectedAdapter = true };
            uint hostMask = ~Selected.Mask;
            if (hostMask == UInt32.MaxValue || (hostMask & (hostMask + 1)) != 0 || !Unicast(Selected.Address))
                throw new InvalidOperationException("当前网卡 IPv4 配置无效，请检查网卡设置。");
            Guid guid;
            if (!Guid.TryParse(nic.Id, out guid))
                throw new InvalidOperationException("网卡标识无效，请刷新后重试。");
            id = guid;
            Verify(ConvertInterfaceGuidToLuid(ref guid, out luid), "无法找到所选网卡，请刷新后重试。");
        }

        public List<Discovery.Local> Locals(bool requireConnection)
        {
            var result = new List<Discovery.Local>();
            foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
            {
                Guid current;
                bool selected = Guid.TryParse(adapter.Id, out current) && current == id;
                if (!adapter.Supports(NetworkInterfaceComponent.IPv4)) continue;
                var props = adapter.GetIPProperties();
                if (selected)
                {
                    if (!Wired(adapter.NetworkInterfaceType) || props.GetIPv4Properties().Index != index)
                        throw new InvalidOperationException("所选网卡已变更，请刷新后重试。");
                    if (requireConnection && adapter.OperationalStatus != OperationalStatus.Up)
                        throw new InvalidOperationException("网线已断开，请检查有线连接。");
                }
                foreach (var ip in props.UnicastAddresses)
                {
                    if (ip.Address.AddressFamily != AddressFamily.InterNetwork || ip.IPv4Mask == null) continue;
                    result.Add(new Discovery.Local {
                        Address = Discovery.Number(ip.Address.ToString()),
                        Mask = Discovery.Number(ip.IPv4Mask.ToString()), SelectedAdapter = selected
                    });
                }
            }
            if (!result.Any(a => a.SelectedAdapter && a.Address == Selected.Address && a.Mask == Selected.Mask))
                throw new InvalidOperationException("网卡或地址已变更，请刷新后重试。");
            return result;
        }

        internal static bool Wired(NetworkInterfaceType type)
        {
            return type == NetworkInterfaceType.Ethernet || type == NetworkInterfaceType.Ethernet3Megabit ||
                type == NetworkInterfaceType.FastEthernetFx || type == NetworkInterfaceType.FastEthernetT ||
                type == NetworkInterfaceType.GigabitEthernet;
        }

        public IEnumerable<Device> Neighbors()
        {
            IntPtr table;
            int error = GetIpNetTable2(2, out table);
            if (error == 232) yield break; // ERROR_NO_DATA
            Verify(error, "无法读取 Windows 邻居表。");
            try { foreach (var device in ReadTable(table, luid, index)) yield return device; }
            finally { FreeMibTable(table); }
        }

        internal static IEnumerable<Device> ReadTable(IntPtr table, ulong luid, int index)
        {
            int count = Marshal.ReadInt32(table);
            int stride = Marshal.SizeOf(typeof(Neighbor));
            for (int i = 0; i < count; i++)
            {
                // MIB_IPNET_TABLE2 pads the count to the alignment of NET_LUID.
                IntPtr address = IntPtr.Add(table, checked(8 + i * stride));
                var row = (Neighbor)Marshal.PtrToStructure(address, typeof(Neighbor));
                if (row.Luid != luid || row.Index != index) continue;
                var device = FromRow(row, false);
                if (device != null) yield return device;
            }
        }

        public Device Resolve(uint source, uint destination)
        {
            var row = new Neighbor { Address = new Address(destination), Luid = luid, Index = index };
            var local = new Address(source);
            // ResolveIpNetEntry2 refreshes the neighbor record. Leave permanent
            // entries untouched and don't try to resolve if the lookup failed.
            var existing = row;
            int lookup = GetIpNetEntry2(ref existing);
            if (lookup == 0 && existing.State == 6) return null;
            if (lookup != 1168) Verify(lookup, "无法读取直连设备邻居记录。");
            int status = ResolveIpNetEntry2(ref row, ref local);
            switch (status)
            {
                case 0:
                    if (row.Luid != luid || row.Index != index || row.Address.Value != destination) return null;
                    return FromRow(row, true);
                case 53: case 67: case 1168: case 1231: case 1232: case 1460:
                    return null; // No link-layer reply
                default:
                    Verify(status, "Windows 无法解析直连设备地址。");
                    return null;
            }
        }

        static bool Unicast(uint ip)
        {
            return (ip >> 24) != 0 && (ip >> 24) != 127 && (ip >> 24) < 224;
        }

        internal static Device FromRow(Neighbor row, bool active)
        {
            if (row.Address.Family != 2 || !Unicast(row.Address.Value) || row.Length != 6 ||
                row.State < 2 || row.State > 5 || (row.Flags & 2) != 0 ||
                (row.Mac & 1) != 0 || (row.Mac & 0xffffffffffffUL) == 0) return null;
            return new Device {
                IP = Discovery.Text(row.Address.Value), Seen = DateTime.Now,
                Mac = BitConverter.ToString(BitConverter.GetBytes(row.Mac), 0, 6).Replace('-', ':'),
                Source = active ? "主动 ARP" : "被动 ARP"
            };
        }

        public IDisposable Temporary(uint address, CancellationToken cancel)
        {
            // Create a nonpersistent address. Windows performs duplicate-address
            // detection. A finite lifetime also covers abnormal process termination.
            var row = new UnicastRow();
            InitializeUnicastIpAddressEntry(ref row);
            row.Address = new Address(address);
            row.Luid = luid;
            row.Index = index;
            row.Prefix = 24;
            row.PrefixOrigin = row.SuffixOrigin = 1; // Manual
            row.SkipAsSource = 1;
            row.Valid = row.Preferred = 300;
            cancel.ThrowIfCancellationRequested();
            int error = CreateUnicastIpAddressEntry(ref row);
            if (error == 5010 || error == 183) return null; // Already exists; never remove.
            if (error == 5)
                throw new InvalidOperationException("临时添加地址需要管理员权限，请以管理员身份运行，或仅检查当前网段。");
            Verify(error, "无法添加临时探测地址 " + Discovery.Text(address) + "。");
            return TemporaryAddress.WaitForAddress(row, cancel, GetUnicastIpAddressEntry, DeleteUnicastIpAddressEntry);
        }

        internal sealed class TemporaryAddress : IDisposable
        {
            internal delegate int AddressCall(ref UnicastRow address);
            readonly UnicastRow row;
            readonly AddressCall read, remove;
            long? created;
            bool released;

            TemporaryAddress(UnicastRow row, AddressCall read, AddressCall remove)
            {
                this.row = row;
                this.read = read;
                this.remove = remove;
            }

            internal static IDisposable WaitForAddress(UnicastRow row, CancellationToken cancel, AddressCall read, AddressCall remove)
            {
                var lease = new TemporaryAddress(row, read, remove);
                bool ready = false;
                try
                {
                    for (int i = 0; i < 60; i++)
                    {
                        var current = row;
                        Verify(read(ref current), "读取临时地址失败。");
                        if (!lease.created.HasValue) lease.created = current.Created;
                        if (!lease.Owns(current)) return null;
                        cancel.ThrowIfCancellationRequested();
                        if (current.DadState == 4) // IpDadStatePreferred
                        {
                            ready = true;
                            return lease;
                        }
                        if (current.DadState == 2) break; // IpDadStateDuplicate
                        cancel.WaitHandle.WaitOne(100);
                    }
                    return null;
                }
                finally { if (!ready) lease.Dispose(); }
            }

            bool Owns(UnicastRow current)
            {
                return current.Created == created && current.Luid == row.Luid && current.Index == row.Index &&
                       current.Address.Value == row.Address.Value && current.Prefix == row.Prefix &&
                       current.SkipAsSource == row.SkipAsSource && current.Valid <= row.Valid;
            }

            public void Dispose()
            {
                if (released) return;
                released = true;
                var current = row;
                string message = "请检查网卡上的临时地址 " + Discovery.Text(row.Address.Value) + " 是否已移除。";
                int error = read(ref current);
                if (error == 1168) return;
                Verify(error, message);
                // If the first read failed we cannot prove identity. A finite
                // lifetime removes this address even if the process is killed.
                if (!created.HasValue) throw new InvalidOperationException(message);
                if (!Owns(current)) return;
                error = remove(ref current);
                if (error != 1168) Verify(error, message);
            }
        }

        static void Verify(int status, string message)
        {
            if (status != 0) throw new InvalidOperationException(message + " " + new Win32Exception(status).Message);
        }

        // Windows SDK netioapi.h. Explicit native offsets include the address
        // union's IPv6 space and the physical-address array's unused trailing bytes.
        [StructLayout(LayoutKind.Explicit, Size = 28)]
        internal struct Address
        {
            [FieldOffset(0)] internal ushort Family;
            [FieldOffset(4)] int ipv4;
            internal Address(uint value) { Family = 2; ipv4 = IPAddress.HostToNetworkOrder((int)value); }
            internal uint Value { get { return (uint)IPAddress.NetworkToHostOrder(ipv4); } }
        }

        [StructLayout(LayoutKind.Explicit, Size = 88)]
        internal struct Neighbor
        {
            [FieldOffset(0)] internal Address Address;
            [FieldOffset(28)] internal int Index;
            [FieldOffset(32)] internal ulong Luid;
            [FieldOffset(40)] internal ulong Mac;
            [FieldOffset(72)] internal int Length;
            [FieldOffset(76)] internal int State;
            [FieldOffset(80)] internal byte Flags;
        }

        [StructLayout(LayoutKind.Explicit, Size = 80)]
        internal struct UnicastRow
        {
            [FieldOffset(0)] internal Address Address;
            [FieldOffset(32)] internal ulong Luid;
            [FieldOffset(40)] internal int Index;
            [FieldOffset(44)] internal int PrefixOrigin;
            [FieldOffset(48)] internal int SuffixOrigin;
            [FieldOffset(52)] internal uint Valid;
            [FieldOffset(56)] internal uint Preferred;
            [FieldOffset(60)] internal byte Prefix;
            [FieldOffset(61)] internal byte SkipAsSource;
            [FieldOffset(64)] internal int DadState;
            [FieldOffset(72)] internal long Created;
        }

        const string Helper = "iphlpapi.dll";
        [DllImport(Helper)] static extern int ConvertInterfaceGuidToLuid(ref Guid guid, out ulong luid);
        [DllImport(Helper)] static extern int GetIpNetTable2(ushort family, out IntPtr table);
        [DllImport(Helper)] static extern int GetIpNetEntry2(ref Neighbor row);
        [DllImport(Helper)] static extern void FreeMibTable(IntPtr table);
        [DllImport(Helper)] static extern int ResolveIpNetEntry2(ref Neighbor row, ref Address source);
        [DllImport(Helper)] static extern void InitializeUnicastIpAddressEntry(ref UnicastRow row);
        [DllImport(Helper)] static extern int CreateUnicastIpAddressEntry(ref UnicastRow row);
        [DllImport(Helper)] static extern int GetUnicastIpAddressEntry(ref UnicastRow row);
        [DllImport(Helper)] static extern int DeleteUnicastIpAddressEntry(ref UnicastRow row);
    }
}
