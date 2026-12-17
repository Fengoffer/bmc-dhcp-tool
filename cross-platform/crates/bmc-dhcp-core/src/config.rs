use crate::ipv4::Ipv4AddrExt;
use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NetworkInterface {
    pub id: String,
    pub display_name: String,
    pub ipv4_addresses: Vec<Ipv4AddrExt>,
    pub subnet_mask: Option<Ipv4AddrExt>,
    pub is_wired: bool,
    pub is_active: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AddressPool {
    pub start: Ipv4AddrExt,
    pub end: Ipv4AddrExt,
}

impl AddressPool {
    pub fn new(start: Ipv4AddrExt, end: Ipv4AddrExt) -> Result<Self, ConfigError> {
        if end < start {
            return Err(ConfigError::PoolEndBeforeStart);
        }
        Ok(Self { start, end })
    }

    pub fn contains(&self, address: Ipv4AddrExt) -> bool {
        self.start <= address && address <= self.end
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DhcpConfig {
    pub interface_id: String,
    pub server_ip: Ipv4AddrExt,
    pub subnet_mask: Ipv4AddrExt,
    pub pool: AddressPool,
    pub lease_duration_seconds: u32,
    pub router_ip: Option<Ipv4AddrExt>,
    pub dns_servers: Vec<Ipv4AddrExt>,
}

impl DhcpConfig {
    pub fn new(
        interface_id: impl Into<String>,
        server_ip: Ipv4AddrExt,
        subnet_mask: Ipv4AddrExt,
        pool_start: Ipv4AddrExt,
        pool_end: Ipv4AddrExt,
        lease_duration_seconds: u32,
    ) -> Result<Self, ConfigError> {
        let interface_id = interface_id.into();
        if interface_id.trim().is_empty() {
            return Err(ConfigError::MissingInterface);
        }
        if lease_duration_seconds == 0 {
            return Err(ConfigError::InvalidLeaseDuration);
        }

        let pool = AddressPool::new(pool_start, pool_end)?;
        let network = server_ip.network_address(subnet_mask);
        let broadcast = server_ip.broadcast_address(subnet_mask);

        for address in [pool.start, pool.end] {
            if !server_ip.is_same_subnet(address, subnet_mask) {
                return Err(ConfigError::PoolOutsideSubnet);
            }
            if address == network {
                return Err(ConfigError::PoolUsesNetworkAddress);
            }
            if address == broadcast {
                return Err(ConfigError::PoolUsesBroadcastAddress);
            }
        }

        if pool.contains(server_ip) {
            return Err(ConfigError::PoolContainsServerAddress);
        }

        Ok(Self {
            interface_id,
            server_ip,
            subnet_mask,
            pool,
            lease_duration_seconds,
            router_ip: None,
            dns_servers: Vec::new(),
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum ConfigError {
    #[error("请选择网卡")]
    MissingInterface,
    #[error("结束 IP 不能小于起始 IP")]
    PoolEndBeforeStart,
    #[error("地址池必须和本机 IP 位于同一网段")]
    PoolOutsideSubnet,
    #[error("地址池不能使用网络地址")]
    PoolUsesNetworkAddress,
    #[error("地址池不能使用广播地址")]
    PoolUsesBroadcastAddress,
    #[error("地址池不能包含本机 IP")]
    PoolContainsServerAddress,
    #[error("租约时间必须大于 0")]
    InvalidLeaseDuration,
}

impl ConfigError {
    pub const fn code(&self) -> &'static str {
        "invalid_argument"
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_valid_pool() {
        let config = DhcpConfig::new(
            "eth0",
            "192.168.8.1".parse().unwrap(),
            "255.255.255.0".parse().unwrap(),
            "192.168.8.50".parse().unwrap(),
            "192.168.8.254".parse().unwrap(),
            3600,
        )
        .unwrap();
        assert_eq!(config.pool.start.to_string(), "192.168.8.50");
        assert_eq!(config.pool.end.to_string(), "192.168.8.254");
    }

    #[test]
    fn rejects_pool_outside_subnet() {
        let err = DhcpConfig::new(
            "eth0",
            "192.168.8.1".parse().unwrap(),
            "255.255.255.0".parse().unwrap(),
            "192.168.9.50".parse().unwrap(),
            "192.168.9.60".parse().unwrap(),
            3600,
        )
        .unwrap_err();
        assert_eq!(err.code(), "invalid_argument");
    }

    #[test]
    fn rejects_pool_containing_server_ip() {
        let err = DhcpConfig::new(
            "eth0",
            "192.168.8.1".parse().unwrap(),
            "255.255.255.0".parse().unwrap(),
            "192.168.8.1".parse().unwrap(),
            "192.168.8.10".parse().unwrap(),
            3600,
        )
        .unwrap_err();
        assert_eq!(err, ConfigError::PoolContainsServerAddress);
    }
}
