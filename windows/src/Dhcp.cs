using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace DhcpTool
{
    // IPv4 values are stored in network significance order, e.g. 192.168.8.1 = 0xc0a80801.
    internal sealed class DhcpSettings
    {
        public readonly uint Server, Mask, First, Last, Gateway, Seconds;
        public readonly uint[] Dns;
        public readonly bool ReleaseOnDisconnect;
        public readonly int Index;
        public readonly string InterfaceId, SystemMask;
        private readonly HashSet<uint> reserved = new HashSet<uint>();

        public static uint Parse(string text, string label)
        {
            var parts = (text ?? "").Trim().Split('.');
            uint result = 0;
            if (parts.Length == 4)
            {
                foreach (string part in parts)
                {
                    byte octet;
                    if (part.Length > 3 || !byte.TryParse(part, NumberStyles.None,
                        CultureInfo.InvariantCulture, out octet))
                        throw new ArgumentException(label + " 的 IPv4 格式不正确");
                    result = (result << 8) | octet;
                }
                return result;
            }
            throw new ArgumentException("请输入完整的" + label + "（IPv4）");
        }

        public static string Text(uint ip) { return new IPAddress(Bytes(ip)).ToString(); }

        public static byte[] Bytes(uint ip)
        {
            return new[] { (byte)(ip >> 24), (byte)(ip >> 16), (byte)(ip >> 8), (byte)ip };
        }

        private static void CheckHost(uint ip, string label)
        {
            if ((ip >> 24) == 0 || (ip >> 24) == 127 || (ip >> 24) >= 224)
                throw new ArgumentException(label + " 必须是有效的单播 IPv4 地址");
        }

        public DhcpSettings(Pool pool)
        {
            if (pool == null || pool.Nic == null) throw new ArgumentException("请选择有线网卡");
            Index = pool.Nic.Index;
            InterfaceId = pool.Nic.Id;
            Server = Parse(pool.Nic.IP, "网卡 IP");
            SystemMask = pool.Nic.Mask;
            First = Parse(pool.Start, "开始 IP");
            Last = Parse(pool.End, "结束 IP");
            Mask = Parse(pool.Mask, "子网掩码");
            CheckHost(Server, "网卡 IP");
            CheckHost(First, "开始 IP");
            CheckHost(Last, "结束 IP");
            if (Mask == 0 || ~Mask < 3 || (~Mask & (~Mask + 1)) != 0)
                throw new ArgumentException("子网掩码必须连续并至少包含两个可用主机地址");
            uint network = Server & Mask;
            uint broadcast = network | ~Mask;
            if ((First & Mask) != network || (Last & Mask) != network)
                throw new ArgumentException("地址池必须和所选网卡位于同一网段");
            if (First > Last) throw new ArgumentException("结束 IP 不能小于开始 IP");
            if (First == network || Last == broadcast || Server == network || Server == broadcast)
                throw new ArgumentException("网卡和地址池不能使用网络地址或广播地址");
            if (First <= Server && Server <= Last)
                throw new ArgumentException("地址池不能包含本机 IP，请调整开始或结束 IP");
            if (pool.Minutes < 0 || pool.Minutes > 10080)
                throw new ArgumentException("租期应为 0 至 10080 分钟");
            ReleaseOnDisconnect = pool.Minutes == 0;
            Seconds = ReleaseOnDisconnect ? 3600 : (uint)(pool.Minutes * 60);
            if (!string.IsNullOrWhiteSpace(pool.Gateway))
            {
                Gateway = Parse(pool.Gateway, "网关");
                CheckHost(Gateway, "网关");
                if (Gateway <= network || Gateway >= broadcast)
                    throw new ArgumentException("网关必须是同一网段内的可用地址");
                reserved.Add(Gateway);
            }
            Dns = (pool.Dns ?? new string[0]).Select(x => Parse(x, "DNS")).Distinct().ToArray();
            if (Dns.Length > 63) throw new ArgumentException("DNS 地址数量超过 DHCP 选项容量");
            foreach (uint ip in Dns)
            {
                CheckHost(ip, "DNS");
                reserved.Add(ip);
            }
            if (reserved.Count(x => x >= First && x <= Last) == Last - First + 1)
                throw new ArgumentException("地址池除去网关和 DNS 后没有可分配的地址");
        }

        public bool Assignable(uint ip) { return ip >= First && ip <= Last && !reserved.Contains(ip); }
    }

    internal sealed class DhcpRequest
    {
        public byte Type;
        public uint ClientAddress, Requested, Server;
        public string Mac, Identity, HostName, VendorClass;
        private byte[] clientId, header;

        private static uint Read(byte[] data, int index)
        {
            return (uint)data[index] << 24 | (uint)data[index + 1] << 16 |
                   (uint)data[index + 2] << 8 | data[index + 3];
        }

        private static string Label(byte[] data, int offset, int length)
        {
            var s = Encoding.UTF8.GetString(data, offset, length);
            return new string(s.Where(c => !char.IsControl(c)).ToArray()).Trim();
        }

        public static DhcpRequest Decode(byte[] data, int count)
        {
            // Direct Ethernet clients only. Never serve a relay or a BOOTP reply.
            if (count < 244 || count > data.Length || data[0] != 1 || data[1] != 1 || data[2] != 6 ||
                data[3] != 0 || Read(data, 24) != 0 || Read(data, 236) != 0x63825363) return null;
            var p = new DhcpRequest {
                header = data.Take(34).ToArray(),
                ClientAddress = Read(data, 12),
                Mac = BitConverter.ToString(data, 28, 6).Replace('-', ':')
            };
            if (p.Mac == "00:00:00:00:00:00" || (data[28] & 1) != 0) return null;
            for (int i = 240; i < count; )
            {
                int code = data[i++];
                if (code == 255) return p.Type == 0 ? null : p;
                if (code == 0) continue;
                if (i >= count) return null;
                int length = data[i++];
                if (length > count - i) return null;
                switch (code)
                {
                    case 53:
                        if (length != 1 || p.Type != 0) return null;
                        p.Type = data[i];
                        if (p.Type != 1 && p.Type != 3 && p.Type != 4 && p.Type != 7) return null;
                        break;
                    case 50:
                        if (length != 4 || p.Requested != 0 || Read(data, i) == 0) return null;
                        p.Requested = Read(data, i);
                        break;
                    case 54:
                        if (length != 4 || p.Server != 0 || Read(data, i) == 0) return null;
                        p.Server = Read(data, i);
                        break;
                    case 61:
                        if (length == 0 || p.clientId != null) return null;
                        p.clientId = new byte[length];
                        Buffer.BlockCopy(data, i, p.clientId, 0, length);
                        p.Identity = BitConverter.ToString(p.clientId);
                        break;
                    case 12: p.HostName = Label(data, i, length); break;
                    case 60: p.VendorClass = Label(data, i, length); break;
                }
                i += length;
            }
            return null;
        }

        public uint Destination(byte response)
        {
            return response == 6 || (header[10] & 128) != 0 || ClientAddress == 0
                ? uint.MaxValue : ClientAddress;
        }

        private static void Option(List<byte> data, byte code, byte[] value)
        {
            data.Add(code);
            data.Add((byte)value.Length);
            data.AddRange(value);
        }

        public byte[] Reply(DhcpSettings config, byte type, uint address)
        {
            var prefix = new byte[240];
            prefix[0] = 2;
            prefix[1] = 1;
            prefix[2] = 6;
            Buffer.BlockCopy(header, 4, prefix, 4, 4);
            prefix[10] = (byte)(header[10] & 128);
            Buffer.BlockCopy(header, 28, prefix, 28, 6);
            if (type != 6)
            {
                Buffer.BlockCopy(DhcpSettings.Bytes(address), 0, prefix, 16, 4);
                Buffer.BlockCopy(DhcpSettings.Bytes(config.Server), 0, prefix, 20, 4);
            }
            Buffer.BlockCopy(DhcpSettings.Bytes(0x63825363), 0, prefix, 236, 4);
            var data = new List<byte>(prefix);
            Option(data, 53, new[] { type });
            Option(data, 54, DhcpSettings.Bytes(config.Server));
            if (clientId != null) Option(data, 61, clientId);
            if (type != 6)
            {
                Option(data, 1, DhcpSettings.Bytes(config.Mask));
                if (config.Gateway != 0) Option(data, 3, DhcpSettings.Bytes(config.Gateway));
                if (config.Dns.Length != 0) Option(data, 6, config.Dns.SelectMany(DhcpSettings.Bytes).ToArray());
                Option(data, 51, DhcpSettings.Bytes(config.Seconds));
                Option(data, 58, DhcpSettings.Bytes(config.Seconds / 2));
                Option(data, 59, DhcpSettings.Bytes(config.Seconds * 7 / 8));
            }
            data.Add(255);
            while (data.Count < 300) data.Add(0);
            return data.ToArray();
        }
    }

    // All lease state is owned by the UDP worker. A pending probe or a failed send
    // cannot commit an address. Pending requests are retried against current ownership.
    internal sealed class DhcpEngine
    {
        private sealed class Binding
        {
            public uint Address;
            public Lease Lease;
            public bool Ack, Verified, AckByMac;
        }

        internal enum Check { Pending, Unknown, Available, Owner, Conflict }
        internal enum Outcome { Done, Pending, Retry }

        private readonly DhcpSettings cfg;
        private readonly Action<string> log;
        private readonly Func<uint, string, Check> probe;
        private readonly Action<uint, byte[]> send;
        private readonly Func<DateTime> now;
        private readonly Dictionary<uint, Binding> held = new Dictionary<uint, Binding>();
        private readonly Dictionary<uint, DateTime> quarantine = new Dictionary<uint, DateTime>();
        public bool Changed { get; private set; }

        public DhcpEngine(DhcpSettings config, Action<string> logger, Func<uint, string, Check> check,
                          Action<uint, byte[]> transmit, Func<DateTime> clock, Lease[] retained)
        {
            cfg = config;
            log = logger;
            probe = check;
            send = transmit;
            now = clock;
            foreach (var l in retained ?? new Lease[0])
            {
                if (l.Expires <= now()) continue;
                uint ip = DhcpSettings.Parse(l.IP, "已分配 IP");
                if (cfg.Assignable(ip)) held[ip] = new Binding { Address = ip, Lease = l, Ack = true };
            }
            Changed = true;
        }

        public Lease[] Snapshot()
        {
            Changed = false;
            return held.Values.Where(b => b.Ack).OrderBy(b => b.Address).Select(b => b.Lease).ToArray();
        }

        public void Expire()
        {
            var instant = now();
            foreach (var b in held.Values.Where(x => x.Lease.Expires <= instant).ToArray())
            {
                held.Remove(b.Address);
                Changed |= b.Ack;
            }
            foreach (var ip in quarantine.Where(x => x.Value <= instant).Select(x => x.Key).ToArray())
                quarantine.Remove(ip);
        }

        public void Disconnect()
        {
            foreach (var b in held.Values.ToArray())
            {
                b.Verified = false;
                if (!b.Ack || cfg.ReleaseOnDisconnect)
                {
                    held.Remove(b.Address);
                    Changed |= b.Ack;
                }
            }
        }

        // On a cable change only a fresh response from the original MAC can
        // extend its reservation. Other clients' deadlines are not touched.
        public bool Recheck(uint ip)
        {
            Binding b;
            if (!held.TryGetValue(ip, out b) || b.Verified || !b.Ack || cfg.ReleaseOnDisconnect) return true;
            var result = probe(ip, b.Lease.Mac);
            if (result == Check.Pending) return false;
            if (result == Check.Owner)
            {
                b.Verified = true;
                b.Lease = Extend(b.Lease, now().AddSeconds(cfg.Seconds), b.Lease.ClientId);
                Changed = true;
                log("已核实原设备并保留地址 " + b.Lease.IP + "  " + b.Lease.Mac);
            }
            return true;
        }

        private static Lease Extend(Lease l, DateTime deadline, string identity)
        {
            return new Lease { Mac = l.Mac, IP = l.IP, Assigned = l.Assigned,
                Expires = deadline > l.Expires ? deadline : l.Expires, ClientId = identity,
                HostName = l.HostName, VendorClass = l.VendorClass };
        }

        private Binding Match(DhcpRequest request)
        {
            // Option 61 takes precedence. Some controllers omit it in the
            // follow-up REQUEST. Only infer it for a single unambiguous MAC.
            if (request.Identity != null)
            {
                var identified = held.Values.FirstOrDefault(b => b.Lease.ClientId == request.Identity);
                if (identified != null) return identified;
            }
            var matches = held.Values.Where(b => b.Lease.Mac == request.Mac).ToArray();
            var legacy = matches.FirstOrDefault(b => b.Lease.ClientId == null);
            if (legacy != null) return legacy;
            return request.Identity == null && matches.Length == 1 ? matches[0] : null;
        }

        private Outcome Reject(DhcpRequest request, uint address)
        {
            if (request.Type == 3)
            {
                send(uint.MaxValue, request.Reply(cfg, 6, 0));
                log("已发送 NAK，" + request.Mac + " 请求的 " + DhcpSettings.Text(address) + " 不可用");
            }
            else log("没有可分配的地址，等待空闲租约");
            return Outcome.Done;
        }

        public Outcome Handle(DhcpRequest request)
        {
            Expire();
            if (request.Server != 0 && request.Server != cfg.Server) return Outcome.Done;
            var prior = Match(request);
            uint target = request.ClientAddress != 0 ? request.ClientAddress : request.Requested;
            if (request.Type == 4 || request.Type == 7)
            {
                if (prior == null || prior.Address != target || prior.Lease.Mac != request.Mac ||
                    (request.Identity != prior.Lease.ClientId && !(request.Identity == null && prior.AckByMac)))
                    return Outcome.Done;
                held.Remove(target);
                Changed |= prior.Ack;
                if (request.Type == 4) quarantine[target] = now().AddMinutes(10);
                log((request.Type == 4 ? "收到 DECLINE，已隔离 " : "收到 RELEASE，已回收 ") + prior.Lease.IP);
                return Outcome.Done;
            }

            bool ack = request.Type == 3;
            if (ack)
            {
                if (target == 0 || (request.ClientAddress != 0 && (request.Requested != 0 || request.Server != 0)))
                    return Outcome.Done;
                if (!cfg.Assignable(target) || quarantine.ContainsKey(target) ||
                    (prior != null ? prior.Address != target : held.ContainsKey(target)))
                    return Reject(request, target);
            }
            else target = prior == null ? cfg.First : prior.Address;

            while (true)
            {
                if (!ack && prior == null)
                {
                    while (target <= cfg.Last && (!cfg.Assignable(target) ||
                        held.ContainsKey(target) || quarantine.ContainsKey(target))) target++;
                    if (target > cfg.Last) return Reject(request, target);
                }
                if (prior != null && prior.Verified && prior.Lease.Mac == request.Mac) break;
                Check result = probe(target, request.Mac);
                if (result == Check.Pending) return Outcome.Pending;
                if (result == Check.Unknown) return Outcome.Retry;
                if (result != Check.Conflict) break;
                if (prior != null)
                {
                    held.Remove(target);
                    Changed |= prior.Ack;
                    prior = null;
                }
                quarantine[target] = now().AddMinutes(10);
                log("检测到地址冲突，已隔离 " + DhcpSettings.Text(target));
                if (ack) return Reject(request, target);
                target = cfg.First;
            }

            byte type = (byte)(ack ? 5 : 2);
            send(request.Destination(type), request.Reply(cfg, type, target));
            DateTime sent = now();
            var previous = prior == null ? null : prior.Lease;
            var id = request.Identity ?? (previous == null ? null : previous.ClientId);
            if (!ack && prior != null && prior.Ack)
            {
                // Repeated DISCOVER must never downgrade an existing ACK to a short offer.
                bool returning = request.Mac == previous.Mac;
                prior.AckByMac |= previous.ClientId == null && id != null;
                prior.Verified = returning;
                prior.Lease = Extend(previous,
                    sent.AddSeconds(returning && !cfg.ReleaseOnDisconnect ? cfg.Seconds : 15u), id);
                Changed = true;
            }
            else
            {
                var lease = new Lease { IP = DhcpSettings.Text(target), Mac = request.Mac, Assigned = sent,
                    Expires = sent.AddSeconds(ack ? cfg.Seconds : 15u), ClientId = id,
                    HostName = request.HostName ?? (previous == null ? null : previous.HostName),
                    VendorClass = request.VendorClass ?? (previous == null ? null : previous.VendorClass) };
                held[target] = new Binding { Address = target, Lease = lease, Ack = ack, Verified = true,
                    AckByMac = ack && request.Identity == null };
                Changed |= ack;
            }
            log("已发送 " + (ack ? "ACK" : "Offer") + "  " + request.Mac + " → " + DhcpSettings.Text(target));
            return Outcome.Done;
        }
    }

    internal static class DhcpNative
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct WsaBuf { public int Length; public IntPtr Data; }

        [StructLayout(LayoutKind.Sequential)]
        private struct WsaMsg
        {
            public IntPtr Destination;
            public int AddressLength;
            public IntPtr Buffers;
            public int Count;
            public WsaBuf Control;
            public int Flags;
        }

        [DllImport("ws2_32.dll", SetLastError = true)]
        private static extern int WSASendMsg(IntPtr socket, ref WsaMsg message, int flags,
                                             out int bytesSent, IntPtr overlapped, IntPtr completion);

        // IP_PKTINFO on each datagram pins BOTH source address and outgoing
        // interface, including for 255.255.255.255. Never retry on a default route.
        public static void Send(Socket socket, int index, uint source, uint destination, int port, byte[] payload)
        {
            int controlSize = IntPtr.Size + 16; // WSACMSGHDR + IN_PKTINFO
            int bufferSize = Marshal.SizeOf(typeof(WsaBuf));
            IntPtr memory = Marshal.AllocHGlobal(16 + controlSize + bufferSize + payload.Length);
            try
            {
                var address = new IPEndPoint(new IPAddress(DhcpSettings.Bytes(destination)), port).Serialize();
                for (int i = 0; i < 16; ++i) Marshal.WriteByte(memory, i, address[i]);
                IntPtr control = memory + 16;
                Marshal.WriteIntPtr(control, new IntPtr(controlSize));
                Marshal.WriteInt32(control, IntPtr.Size, 0); // IPPROTO_IP
                Marshal.WriteInt32(control, IntPtr.Size + 4, 19); // IP_PKTINFO
                Marshal.Copy(DhcpSettings.Bytes(source), 0, control + IntPtr.Size + 8, 4);
                Marshal.WriteInt32(control, IntPtr.Size + 12, index);
                IntPtr buffer = control + controlSize;
                Marshal.Copy(payload, 0, buffer + bufferSize, payload.Length);
                Marshal.StructureToPtr(new WsaBuf { Length = payload.Length, Data = buffer + bufferSize }, buffer, false);
                var message = new WsaMsg {
                    Destination = memory, AddressLength = 16, Buffers = buffer, Count = 1,
                    Control = new WsaBuf { Length = controlSize, Data = control }
                };
                int sent;
                if (WSASendMsg(socket.Handle, ref message, 0, out sent, IntPtr.Zero, IntPtr.Zero) != 0)
                    throw new SocketException(Marshal.GetLastWin32Error());
                if (sent != payload.Length) throw new SocketException((int)SocketError.MessageSize);
                GC.KeepAlive(socket);
            }
            finally { Marshal.FreeHGlobal(memory); }
        }

        [StructLayout(LayoutKind.Explicit, Size = 28)]
        private struct SockAddr
        {
            [FieldOffset(0)] public ushort Family;
            [FieldOffset(4)] public int Address;
            public SockAddr(uint ip)
            {
                Family = 2;
                Address = IPAddress.HostToNetworkOrder(unchecked((int)ip));
            }
        }

        // MIB_IPNET_ROW2, including padding around the 64-bit NET_LUID.
        [StructLayout(LayoutKind.Explicit, Size = 88)]
        private struct Neighbor
        {
            [FieldOffset(0)] public SockAddr Address;
            [FieldOffset(28)] public int InterfaceIndex;
            [FieldOffset(32)] public ulong Luid;
            [FieldOffset(40)] public ulong HardwareAddress;
            [FieldOffset(72)] public uint Length;
            [FieldOffset(76)] public int State;
        }

        [DllImport("iphlpapi.dll")]
        private static extern uint GetIpNetEntry2(ref Neighbor row);
        [DllImport("iphlpapi.dll")]
        private static extern uint ResolveIpNetEntry2(ref Neighbor row, ref SockAddr source);

        // Null = unknown, empty = fresh ARP completed without finding a neighbor.
        // Protect permanent entries and distinguish an OS error from an unused IP.
        public static string Resolve(DhcpSettings config, uint ip)
        {
            var source = new SockAddr(config.Server);
            var row = new Neighbor { Address = new SockAddr(ip), InterfaceIndex = config.Index };
            var previous = row;
            uint result = GetIpNetEntry2(ref previous);
            if (result == 0 && previous.State == 6) return "permanent";
            if (result != 0 && result != 1168) return null;
            result = ResolveIpNetEntry2(ref row, ref source);
            if (result == 67) return ""; // ERROR_BAD_NET_NAME, no ARP reply
            if (result != 0 || row.InterfaceIndex != config.Index || row.Length != 6) return null;
            return BitConverter.ToString(BitConverter.GetBytes(row.HardwareAddress), 0, 6).Replace('-', ':');
        }

        public static Socket Bind(IPAddress address, int port)
        {
            var sock = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            try
            {
                sock.ExclusiveAddressUse = true;
                sock.EnableBroadcast = true;
                sock.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.PacketInformation, true);
                sock.Bind(new IPEndPoint(address, port));
                return sock;
            }
            catch { sock.Dispose(); throw; }
        }

        public static DhcpRequest Receive(Socket sock, byte[] buffer, int index, int clientPort)
        {
            EndPoint from = new IPEndPoint(IPAddress.Any, 0);
            SocketFlags flags = SocketFlags.None;
            IPPacketInformation packet;
            try
            {
                int count = sock.ReceiveMessageFrom(buffer, 0, buffer.Length, ref flags, ref from, out packet);
                if (packet.Interface != index || ((IPEndPoint)from).Port != clientPort ||
                    (flags & (SocketFlags.Truncated | SocketFlags.ControlDataTruncated)) != 0)
                    return null;
                return DhcpRequest.Decode(buffer, count);
            }
            catch (SocketException e)
            {
                if (e.SocketErrorCode == SocketError.MessageSize || e.SocketErrorCode == SocketError.ConnectionReset)
                    return null;
                throw;
            }
        }
    }

    public sealed class DhcpServer : IDisposable
    {
        private readonly object gate = new object();
        private Socket socket;
        private volatile bool stopped;
        private DhcpSettings config;
        private DhcpEngine engine;
        private Action<string> log;
        private Action<Lease[]> update;
        private readonly HashSet<uint> localAddresses = new HashSet<uint>();
        private readonly List<Waiting> requests = new List<Waiting>();
        private readonly Dictionary<uint, Probe> probes = new Dictionary<uint, Probe>();
        private readonly List<uint> reconnect = new List<uint>();
        private DateTime? waitingForAddress;
        private volatile int generation;

        private sealed class Probe
        {
            public Task<string> Job;
            public DateTime Started;
        }

        private sealed class Waiting
        {
            public DhcpRequest Request;
            public DateTime Next, Deadline;
            public int Retries;
        }

        public static void Validate(Pool pool) { new DhcpSettings(pool); }

        public void Start(Pool pool, Action<string> log, Action<Lease[]> update, Action<string> failed)
        {
            Start(pool, log, update, failed, null);
        }

        public void Start(Pool pool, Action<string> log, Action<Lease[]> update, Action<string> failed, Lease[] retained)
        {
            lock (gate)
            {
                if (stopped || socket != null) throw new InvalidOperationException("请勿重复启动 DHCP 服务");
                config = new DhcpSettings(pool);
                this.log = log;
                this.update = update;
                CheckInterface(false);
                engine = new DhcpEngine(config, log, CheckAddress, Transmit, () => DateTime.Now, retained);
                try
                {
                    socket = DhcpNative.Bind(IPAddress.Any, 67);
                    var thread = new Thread(new ThreadStart(() => Run(failed))) {
                        Name = "DHCP", IsBackground = true
                    };
                    thread.Start();
                }
                catch (SocketException e)
                {
                    Dispose();
                    throw new InvalidOperationException("无法独占 UDP 67，请检查服务冲突和管理员权限。" + e.Message, e);
                }
                catch { Dispose(); throw; }
            }
        }

        public void Dispose()
        {
            lock (gate)
            {
                stopped = true;
                if (socket != null) socket.Dispose();
            }
        }

        private void Transmit(uint destination, byte[] bytes)
        {
            lock (gate)
            {
                if (stopped) throw new OperationCanceledException();
                DhcpNative.Send(socket, config.Index, config.Server, destination, 68, bytes);
            }
        }

        private bool CheckInterface(bool restoring)
        {
            var all = NetworkInterface.GetAllNetworkInterfaces();
            var nic = all.FirstOrDefault(n => string.Equals(n.Id, config.InterfaceId, StringComparison.OrdinalIgnoreCase));
            if (nic == null || !nic.Supports(NetworkInterfaceComponent.IPv4))
                throw new InvalidOperationException("所选网卡已移除或 IPv4 不可用");
            var properties = nic.GetIPProperties();
            if (properties.GetIPv4Properties().Index != config.Index)
                throw new InvalidOperationException("网卡索引已更改，请重新选择网卡");
            if (nic.OperationalStatus != OperationalStatus.Up)
            {
                waitingForAddress = null;
                return false;
            }
            string ip = DhcpSettings.Text(config.Server);
            if (!properties.UnicastAddresses.Any(a => a.Address.ToString() == ip && a.IPv4Mask.ToString() == config.SystemMask))
            {
                // Windows can signal link-up before the configured unicast
                // address has returned. Continue to discard traffic during DAD.
                if (restoring)
                {
                    if (!waitingForAddress.HasValue) waitingForAddress = DateTime.UtcNow.AddSeconds(8);
                    if (DateTime.UtcNow < waitingForAddress.Value) return false;
                }
                throw new InvalidOperationException("网卡 IPv4 地址或子网掩码已更改，请重新选择网卡");
            }
            waitingForAddress = null;
            localAddresses.Clear();
            foreach (var n in all)
            {
                foreach (var a in n.GetIPProperties().UnicastAddresses)
                {
                    if (a.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                    uint local = DhcpSettings.Parse(a.Address.ToString(), "本机 IP");
                    if (local == config.Server && n != nic)
                        throw new InvalidOperationException("多个网卡配置了相同的 IPv4 地址，无法安全选择网卡");
                    localAddresses.Add(local);
                }
            }
            return true;
        }

        private DhcpEngine.Check CheckAddress(uint address, string mac)
        {
            if (localAddresses.Contains(address)) return DhcpEngine.Check.Conflict;
            Probe probe;
            if (!probes.TryGetValue(address, out probe))
            {
                if (probes.Count >= 16 || stopped) return DhcpEngine.Check.Pending;
                int expectedGeneration = generation;
                probes.Add(address, new Probe {
                    Started = DateTime.UtcNow,
                    Job = Task.Run(() => stopped || expectedGeneration != generation ?
                        null : DhcpNative.Resolve(config, address))
                });
                return DhcpEngine.Check.Pending;
            }
            if (!probe.Job.IsCompleted) return DhcpEngine.Check.Pending;
            probes.Remove(address);
            string owner = probe.Job.GetAwaiter().GetResult();
            if (owner == null) return DhcpEngine.Check.Unknown;
            if (owner.Length == 0) return DhcpEngine.Check.Available;
            return owner == mac ? DhcpEngine.Check.Owner : DhcpEngine.Check.Conflict;
        }

        private void Enqueue(DhcpRequest request, DateTime at)
        {
            if (request.Server != 0 && request.Server != config.Server) return;
            requests.RemoveAll(x => x.Request.Mac == request.Mac && x.Request.Identity == request.Identity);
            if (requests.Count >= 128) return;
            requests.Add(new Waiting { Request = request, Next = at, Deadline = at.AddSeconds(15) });
            if (request.Type == 1 || request.Type == 3)
                log("收到 " + (request.Type == 1 ? "DISCOVER  " : "REQUEST  ") + request.Mac);
        }

        private void Process(DateTime at)
        {
            engine.Expire();
            foreach (var ip in probes.Where(x => at > x.Value.Started.AddSeconds(6)).Select(x => x.Key).ToArray())
                probes.Remove(ip);
            foreach (var item in requests.ToArray())
            {
                if (stopped) return;
                if (at > item.Deadline)
                {
                    requests.Remove(item);
                    log("未能及时确认地址，已取消 " + item.Request.Mac + " 的旧请求");
                    continue;
                }
                if (at < item.Next) continue;
                DhcpEngine.Outcome result;
                try { result = engine.Handle(item.Request); }
                catch (SocketException e)
                {
                    log("发送 DHCP 响应失败。" + e.Message);
                    result = DhcpEngine.Outcome.Retry;
                }
                if (result == DhcpEngine.Outcome.Done) requests.Remove(item);
                else if (result == DhcpEngine.Outcome.Retry)
                {
                    if (++item.Retries > 3)
                    {
                        requests.Remove(item);
                        log("未能确认地址或发送响应，等待客户端重新请求");
                    }
                    else
                    {
                        item.Next = at.AddMilliseconds(item.Retries * item.Retries * 120);
                        log("正在重试 " + item.Request.Mac + " 的 DHCP 请求");
                    }
                }
            }
            foreach (var ip in reconnect.Take(6).ToArray())
                if (engine.Recheck(ip)) reconnect.Remove(ip);
        }

        private void Run(Action<string> failed)
        {
            string error = null;
            try
            {
                var buffer = new byte[4096];
                DateTime nextCheck = DateTime.MinValue;
                DateTime connectedAt = DateTime.MinValue;
                bool? connected = null;
                while (!stopped)
                {
                    bool readable = socket.Poll(100000, SelectMode.SelectRead);
                    DateTime at = DateTime.UtcNow;
                    if (at >= nextCheck)
                    {
                        bool link = CheckInterface(connected == false);
                        nextCheck = at.AddMilliseconds(400);
                        if (link != connected)
                        {
                            connected = link;
                            generation++;
                            requests.Clear();
                            reconnect.Clear();
                            probes.Clear();
                            if (!link)
                            {
                                engine.Disconnect();
                                log("网线未连接，DHCP 将继续等待");
                            }
                            else
                            {
                                connectedAt = at;
                                if (!config.ReleaseOnDisconnect)
                                {
                                    var retained = engine.Snapshot();
                                    reconnect.AddRange(retained.Select(l => DhcpSettings.Parse(l.IP, "已分配 IP")));
                                    update(retained);
                                }
                                log("网线已连接，正在等待 DHCP 请求");
                            }
                        }
                    }
                    if (readable)
                    {
                        var request = DhcpNative.Receive(socket, buffer, config.Index, 68);
                        if (connected == true && request != null)
                        {
                            if (connectedAt != DateTime.MinValue && (request.Type == 1 || request.Type == 3))
                            {
                                log("网线接通至首个 DHCP 请求耗时 " + (long)(at - connectedAt).TotalMilliseconds + " 毫秒");
                                connectedAt = DateTime.MinValue;
                            }
                            Enqueue(request, at);
                        }
                    }
                    if (connected == true) Process(at);
                    else engine.Expire();
                    if (!stopped && engine.Changed) update(engine.Snapshot());
                }
            }
            catch (Exception e) { if (!stopped) error = e.Message; }
            finally { Dispose(); }
            if (error != null) failed("DHCP 服务已停止。" + error);
        }
    }
}
