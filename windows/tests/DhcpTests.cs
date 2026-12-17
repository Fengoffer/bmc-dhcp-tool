using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace DhcpTool
{
    public static class DhcpTests
    {
        private const uint First = 0xc0a80832;
        private const uint Server = 0xc0a80801;

        private static void Require(bool condition, string name)
        {
            if (!condition) throw new Exception("DHCP 测试失败 " + name);
        }

        private static Pool Example()
        {
            return new Pool {
                Nic = new Adapter { IP = "192.168.8.1", Mask = "255.255.255.0", Index = 2 },
                Start = "192.168.8.50", End = "192.168.8.51", Mask = "255.255.255.0",
                Gateway = "192.168.8.1", Dns = new[] { "192.168.8.1", "1.1.1.1" }, Minutes = 5
            };
        }

        private static byte[] Packet(byte type, byte mac, uint request = 0, uint current = 0,
                                     uint server = 0, byte id = 0)
        {
            var data = new byte[240];
            data[0] = data[1] = 1;
            data[2] = 6;
            data[4] = 2;
            data[7] = 8;
            data[28] = 2;
            data[33] = mac;
            DhcpSettings.Bytes(current).CopyTo(data, 12);
            new byte[] { 99, 130, 83, 99 }.CopyTo(data, 236);
            var options = new List<byte>(data) { 0, 53, 1, type, 12, 3, 66, 77, 67, 60, 3, 105, 76, 79 };
            if (request != 0)
            {
                options.AddRange(new byte[] { 50, 4 });
                options.AddRange(DhcpSettings.Bytes(request));
            }
            if (server != 0)
            {
                options.AddRange(new byte[] { 54, 4 });
                options.AddRange(DhcpSettings.Bytes(server));
            }
            if (id != 0) options.AddRange(new byte[] { 61, 2, 1, id });
            options.Add(255);
            return options.ToArray();
        }

        private static byte[] Option(byte[] data, int code)
        {
            for (int i = 240; i < data.Length && data[i] != 255; i += data[i + 1] + 2)
                if (data[i] == code) return data.Skip(i + 2).Take(data[i + 1]).ToArray();
            return null;
        }

        // Test the exact WinSock receive and send paths using two ephemeral
        // loopback ports. No DHCP listener, broadcast or physical adapter access.
        private static void Loopback()
        {
            int loop = NetworkInterface.LoopbackInterfaceIndex;
            using (var server = DhcpNative.Bind(IPAddress.Loopback, 0))
            using (var client = DhcpNative.Bind(IPAddress.Loopback, 0))
            {
                server.ReceiveTimeout = client.ReceiveTimeout = 2500;
                int port = ((IPEndPoint)client.LocalEndPoint).Port;
                var buf = new byte[1024];
                var cfg = new DhcpSettings(Example());
                var engine = new DhcpEngine(cfg, _ => {}, (ip, mac) => DhcpEngine.Check.Available,
                    (dst, bytes) => DhcpNative.Send(server, loop, 0x7f000001, 0x7f000001, port, bytes),
                    () => DateTime.Now, null);
                client.SendTo(Packet(1, 1), server.LocalEndPoint);
                Require(DhcpNative.Receive(server, buf, loop + 1, port) == null, "错误接口忽略");
                client.SendTo(Packet(1, 1), server.LocalEndPoint);
                Require(DhcpNative.Receive(server, buf, loop, port + 1) == null, "错误端口忽略");
                for (byte type = 1; type <= 3; type += 2)
                {
                    client.SendTo(Packet(type, 1, type == 1 ? 0u : First), server.LocalEndPoint);
                    var request = DhcpNative.Receive(server, buf, loop, port);
                    Require(request != null && request.Type == type, "回环接收");
                    engine.Handle(request);
                    EndPoint sender = new IPEndPoint(IPAddress.Any, 0);
                    int count = client.ReceiveFrom(buf, ref sender);
                    Require(sender.Equals(server.LocalEndPoint) && count >= 300 &&
                        Option(buf, 53)[0] == (type == 1 ? 2 : 5), "回环发送");
                }
                Require(engine.Snapshot().Single().IP == "192.168.8.50", "回环完成地址申请");
            }
        }

        private static void Validation()
        {
            DhcpServer.Validate(Example());
            foreach (var invalid in new Action<Pool>[] {
                p => p.Start = "192.168.8.0", p => p.End = "192.168.8.255",
                p => p.Start = "192.168.8.52", p => p.Start = "192.168.8.1",
                p => p.End = "192.168.9.51", p => p.End = "192.168.8.256",
                p => p.Nic.IP = "192.168.8.50", p => p.Mask = "255.255.0.255",
                p => p.Mask = "255.255.255.254", p => p.Start = "1.1",
                p => p.Dns = new[] { "invalid" }, p => p.Gateway = "192.168.9.1",
                p => p.Minutes = -1, p => p.Minutes = 10081,
                p => p.Dns = new[] { "192.168.8.50", "192.168.8.51" }
            })
            {
                var pool = Example();
                invalid(pool);
                bool rejected = false;
                try { DhcpServer.Validate(pool); }
                catch (ArgumentException) { rejected = true; }
                Require(rejected, "非法配置未被拒绝");
            }
        }

        private static void Packets()
        {
            var bytes = Packet(3, 1, First, 0, Server, 9);
            for (int size = 0; size < bytes.Length; ++size)
                Require(DhcpRequest.Decode(bytes, size) == null, "截断报文");
            foreach (int i in new[] { 0, 1, 2, 3, 24, 28, 236, 242 })
            {
                var invalid = (byte[])bytes.Clone();
                invalid[i] = 255;
                Require(DhcpRequest.Decode(invalid, invalid.Length) == null, "非法报文头");
            }
            var request = DhcpRequest.Decode(bytes, bytes.Length);
            var cfg = new DhcpSettings(Example());
            var reply = request.Reply(cfg, 5, First);
            Require(reply.Length >= 300 && reply[0] == 2 && reply[4] == 2 && reply[7] == 8 &&
                reply[28] == 2 && reply[33] == 1, "BOOTP 报文");
            Require(Option(reply, 53)[0] == 5 && Option(reply, 54).SequenceEqual(DhcpSettings.Bytes(Server)) &&
                Option(reply, 1).SequenceEqual(DhcpSettings.Bytes(0xffffff00)) &&
                Option(reply, 3).SequenceEqual(DhcpSettings.Bytes(Server)) &&
                Option(reply, 6).SequenceEqual(new byte[] { 192,168,8,1,1,1,1,1 }) &&
                Option(reply, 51).SequenceEqual(DhcpSettings.Bytes(300)) &&
                Option(reply, 58).SequenceEqual(DhcpSettings.Bytes(150)) &&
                Option(reply, 59).SequenceEqual(DhcpSettings.Bytes(262)) &&
                Option(reply, 61).SequenceEqual(new byte[] { 1, 9 }), "DHCP 选项");
            Require(Option(request.Reply(cfg, 6, 0), 51) == null, "NAK 不分配租期");
            Require(request.HostName == "BMC" && request.VendorClass == "iLO", "主机名与厂商标识");
        }

        private sealed class Fixture
        {
            public DateTime Now = DateTime.Now;
            public DhcpEngine Engine;
            public bool FailSend;
            public uint Destination;
            public byte[] Sent;
            public Func<uint, DhcpEngine.Check> Check = ip => DhcpEngine.Check.Available;

            public Fixture(int minutes = 5, Lease[] retained = null)
            {
                var pool = Example();
                pool.Minutes = minutes;
                Engine = new DhcpEngine(new DhcpSettings(pool), _ => {}, (ip, mac) => Check(ip),
                    (destination, reply) => {
                        if (FailSend) throw new SocketException(10065);
                        Destination = destination;
                        Sent = reply;
                    }, () => Now, retained);
            }

            public void Exchange(byte[] bytes, byte type, uint address = 0)
            {
                Sent = null;
                Engine.Handle(DhcpRequest.Decode(bytes, bytes.Length));
                Require(type == 0 ? Sent == null :
                    (Sent != null && Option(Sent, 53)[0] == type &&
                    Sent.Skip(16).Take(4).SequenceEqual(DhcpSettings.Bytes(address))), "响应 " + type);
            }
        }

        private static void Allocation()
        {
            var f = new Fixture();
            f.Exchange(Packet(1, 1, id: 9), 2, First);
            Require(f.Destination == uint.MaxValue && !f.Engine.Snapshot().Any(), "Offer 暂存");
            f.Exchange(Packet(3, 1, First, 0, Server + 1, 9), 0);
            f.Exchange(Packet(3, 1, First, First), 0);
            f.Exchange(Packet(3, 1, First, 0, Server, 9), 5, First);
            f.Exchange(Packet(7, 1, current: First, id: 10), 0);
            f.Exchange(Packet(4, 1, First), 0);
            Require(f.Engine.Snapshot().Single().Expires == f.Now.AddMinutes(5), "非持有者不能释放");
            f.Now = f.Now.AddSeconds(50);
            f.Exchange(Packet(3, 1, current: First), 5, First);
            Require(f.Destination == First && f.Engine.Snapshot().Single().Expires == f.Now.AddMinutes(5),
                "单播续约及省略 Option 61");
            f.Exchange(Packet(1, 1), 2, First);
            Require(f.Engine.Snapshot().Length == 1, "重复发现不影响租约");
            f.Exchange(Packet(3, 2, First), 6);
            f.Exchange(Packet(3, 2, First + 2), 6);
            f.Exchange(Packet(1, 2), 2, First + 1);
            f.Exchange(Packet(1, 3), 0);
            f.Now = f.Now.AddSeconds(16);
            f.Exchange(Packet(1, 3), 2, First + 1);
            f.Exchange(Packet(4, 3, First + 1), 0);
            f.Exchange(Packet(3, 2, First + 1), 6);
            f.Exchange(Packet(7, 1, current: First), 0);
            Require(!f.Engine.Snapshot().Any(), "释放租约");
            f.Now = f.Now.AddMinutes(11);
            f.Exchange(Packet(3, 2, First + 1), 5, First + 1);
        }

        private static void ConflictAndCable()
        {
            var f = new Fixture();
            f.Check = ip => DhcpEngine.Check.Unknown;
            f.Exchange(Packet(3, 1, First), 0);
            f.Check = ip => DhcpEngine.Check.Pending;
            f.Exchange(Packet(1, 1), 0);
            f.Check = ip => ip == First ? DhcpEngine.Check.Conflict : DhcpEngine.Check.Available;
            f.Exchange(Packet(1, 1), 2, First + 1);
            f.FailSend = true;
            bool caught = false;
            try { f.Exchange(Packet(3, 1, First + 1), 5, First + 1); }
            catch (SocketException) { caught = true; }
            Require(caught && !f.Engine.Snapshot().Any(), "发送失败不提交");
            f.FailSend = false;
            f.Exchange(Packet(3, 1, First + 1), 5, First + 1);
            f.Engine.Disconnect();
            f.Now = f.Now.AddSeconds(90);
            f.Check = ip => DhcpEngine.Check.Owner;
            f.Engine.Recheck(First + 1);
            Require(f.Engine.Snapshot().Single().Expires == f.Now.AddMinutes(5), "重新接线时核实原设备");
            var restart = new Fixture(5, f.Engine.Snapshot());
            restart.Exchange(Packet(1, 2), 2, First);
            restart.Engine.Disconnect();
            restart.Now = f.Now.AddMinutes(6);
            restart.Engine.Expire();
            Require(!restart.Engine.Snapshot().Any(), "到期清除");
            var zero = new Fixture(0);
            zero.Exchange(Packet(3, 1, First), 5, First);
            Require(Option(zero.Sent, 51).SequenceEqual(DhcpSettings.Bytes(3600)), "零分钟下发一小时");
            zero.Engine.Disconnect();
            Require(!zero.Engine.Snapshot().Any(), "零分钟断线释放");
        }

        public static void Run()
        {
            Validation();
            Packets();
            Allocation();
            ConflictAndCable();
            Loopback();
        }
    }
}
