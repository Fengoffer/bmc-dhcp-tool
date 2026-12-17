use crate::error::PlatformError;
use bmc_dhcp_core::DhcpConfig;

pub const fn transport_supported() -> bool {
    cfg!(any(target_os = "linux", target_os = "windows"))
}

pub fn run_dhcp_service(config: DhcpConfig) -> Result<(), PlatformError> {
    #[cfg(any(target_os = "linux", target_os = "windows"))]
    {
        run_blocking(config)
    }

    #[cfg(not(any(target_os = "linux", target_os = "windows")))]
    {
        let _ = config;
        Err(PlatformError::UnsupportedPlatform {
            feature: "真实 DHCP UDP transport",
        })
    }
}

#[cfg(any(target_os = "linux", target_os = "windows"))]
fn run_blocking(config: DhcpConfig) -> Result<(), PlatformError> {
    use bmc_dhcp_core::{DhcpPacket, DhcpResponseEngine};
    use std::net::UdpSocket;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::Duration;

    let socket = UdpSocket::bind(("0.0.0.0", 67)).map_err(map_socket_open_error)?;
    socket
        .set_broadcast(true)
        .map_err(|error| PlatformError::TransportFailed(error.to_string()))?;
    socket
        .set_read_timeout(Some(Duration::from_secs(1)))
        .map_err(|error| PlatformError::TransportFailed(error.to_string()))?;

    #[cfg(target_os = "linux")]
    {
        use std::os::fd::AsRawFd;
        crate::linux::bind_socket_to_device(socket.as_raw_fd(), &config.interface_id)
            .map_err(|error| PlatformError::TransportFailed(error.to_string()))?;
    }

    let running = Arc::new(AtomicBool::new(true));
    let signal_flag = Arc::clone(&running);
    ctrlc::set_handler(move || {
        signal_flag.store(false, Ordering::SeqCst);
    })
    .map_err(|error| PlatformError::TransportFailed(error.to_string()))?;

    let mut engine = DhcpResponseEngine::new(config);
    let mut buffer = [0_u8; 1500];
    while running.load(Ordering::SeqCst) {
        let count = match socket.recv(&mut buffer) {
            Ok(count) => count,
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                continue;
            }
            Err(error) => return Err(PlatformError::TransportFailed(error.to_string())),
        };
        let request = match DhcpPacket::decode(&buffer[..count]) {
            Ok(packet) => packet,
            Err(_) => continue,
        };
        let response = engine
            .handle(&request)
            .map_err(|error| PlatformError::TransportFailed(error.to_string()))?;
        socket
            .send_to(&response.packet.encode(), ("255.255.255.255", 68))
            .map_err(|error| PlatformError::TransportFailed(error.to_string()))?;
    }
    Ok(())
}

#[cfg(any(target_os = "linux", target_os = "windows"))]
fn map_socket_open_error(error: std::io::Error) -> PlatformError {
    match error.kind() {
        std::io::ErrorKind::PermissionDenied => {
            PlatformError::PermissionDenied("无法绑定 67/UDP，请使用管理员权限运行。".to_string())
        }
        std::io::ErrorKind::AddrInUse => PlatformError::PortInUse(67),
        _ => PlatformError::TransportFailed(error.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_transport_support_by_target() {
        let expected = cfg!(any(target_os = "linux", target_os = "windows"));
        assert_eq!(transport_supported(), expected);
    }
}
