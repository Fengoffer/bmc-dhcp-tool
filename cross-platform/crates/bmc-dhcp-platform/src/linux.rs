use crate::interfaces::InterfaceKind;
use bmc_dhcp_core::Ipv4AddrExt;
use std::fs;
use std::io;

pub fn interface_kind_from_name_and_type(name: &str, sysfs_type: Option<&str>) -> InterfaceKind {
    let normalized_type = sysfs_type.map(str::trim);
    if name == "lo" || normalized_type == Some("772") {
        return InterfaceKind::Loopback;
    }
    if is_virtual_name(name) {
        return InterfaceKind::Virtual;
    }
    if name.starts_with("wl") || name.starts_with("wlan") {
        return InterfaceKind::Wifi;
    }
    if normalized_type == Some("1") {
        return InterfaceKind::Ethernet;
    }
    if name.starts_with("en") || name.starts_with("eth") {
        return InterfaceKind::Ethernet;
    }
    InterfaceKind::Other
}

pub fn parse_proc_net_route_gateway(contents: &str, interface_name: &str) -> Option<Ipv4AddrExt> {
    for line in contents.lines().skip(1) {
        let fields: Vec<&str> = line.split_whitespace().collect();
        if fields.len() < 3 {
            continue;
        }
        if fields[0] != interface_name || fields[1] != "00000000" {
            continue;
        }
        let raw = u32::from_str_radix(fields[2], 16).ok()?;
        return Some(Ipv4AddrExt::from(raw.to_le_bytes()));
    }
    None
}

pub fn read_sysfs_type(interface_name: &str) -> Option<String> {
    fs::read_to_string(format!("/sys/class/net/{interface_name}/type")).ok()
}

pub fn read_operstate_active(interface_name: &str) -> Option<bool> {
    let state = fs::read_to_string(format!("/sys/class/net/{interface_name}/operstate")).ok()?;
    Some(matches!(state.trim(), "up" | "unknown"))
}

fn is_virtual_name(name: &str) -> bool {
    ["docker", "veth", "br-", "virbr", "tun", "tap", "lo"]
        .iter()
        .any(|prefix| name.starts_with(prefix))
}

#[cfg(target_os = "linux")]
pub fn bind_socket_to_device(
    socket_fd: std::os::fd::RawFd,
    interface_name: &str,
) -> io::Result<()> {
    use std::ffi::CString;

    let c_interface = CString::new(interface_name)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid interface name"))?;
    let result = unsafe {
        libc::setsockopt(
            socket_fd,
            libc::SOL_SOCKET,
            libc::SO_BINDTODEVICE,
            c_interface.as_ptr().cast(),
            c_interface.as_bytes_with_nul().len() as libc::socklen_t,
        )
    };
    if result == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[cfg(not(target_os = "linux"))]
pub fn bind_socket_to_device(_socket_fd: i32, _interface_name: &str) -> io::Result<()> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "SO_BINDTODEVICE is Linux-only",
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_linux_interface_names() {
        assert_eq!(
            interface_kind_from_name_and_type("eth0", Some("1")),
            InterfaceKind::Ethernet
        );
        assert_eq!(
            interface_kind_from_name_and_type("enp3s0", Some("1")),
            InterfaceKind::Ethernet
        );
        assert_eq!(
            interface_kind_from_name_and_type("wlan0", Some("1")),
            InterfaceKind::Wifi
        );
        assert_eq!(
            interface_kind_from_name_and_type("docker0", Some("1")),
            InterfaceKind::Virtual
        );
        assert_eq!(
            interface_kind_from_name_and_type("lo", Some("772")),
            InterfaceKind::Loopback
        );
    }

    #[test]
    fn parses_default_gateway_from_proc_net_route() {
        let sample = "\
Iface Destination Gateway Flags RefCnt Use Metric Mask MTU Window IRTT
eth0 00000000 0108A8C0 0003 0 0 100 00000000 0 0 0
eth0 0008A8C0 00000000 0001 0 0 100 00FFFFFF 0 0 0
";
        let gateway = parse_proc_net_route_gateway(sample, "eth0").unwrap();
        assert_eq!(gateway.to_string(), "192.168.8.1");
    }
}
