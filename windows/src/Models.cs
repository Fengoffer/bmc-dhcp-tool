using System;

namespace DhcpTool
{
    public sealed class Adapter
    {
        public string Id, Name, IP, Mask, Mac, Gateway, Dns;
        public int Index;
        public bool Connected;
        public override string ToString()
        {
            int prefix = 0;
            foreach (byte b in System.Net.IPAddress.Parse(Mask).GetAddressBytes())
                for (int i = b; i != 0; i >>= 1) prefix += i & 1;
            return Name + " · " + IP + "/" + prefix + (Connected ? "" : "（未接线）");
        }
    }

    public sealed class Pool
    {
        public Adapter Nic;
        public string Start, End, Mask, Gateway;
        public string[] Dns;
        public int Minutes;
    }

    public sealed class Lease
    {
        public string IP, Mac, HostName, VendorClass;
        public DateTime Assigned, Expires;
        internal string ClientId;
    }

    public sealed class Device
    {
        public string IP, Mac, Source;
        public DateTime Seen;
    }
}
