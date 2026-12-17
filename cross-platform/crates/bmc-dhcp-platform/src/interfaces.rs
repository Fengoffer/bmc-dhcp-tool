use crate::error::PlatformError;
use crate::linux;
use bmc_dhcp_core::Ipv4AddrExt;
use get_if_addrs::{IfAddr, get_if_addrs};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InterfaceKind {
    Ethernet,
    Wifi,
    Loopback,
    Virtual,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InterfaceSummary {
    pub id: String,
    pub display_name: String,
    pub ipv4_address: Ipv4AddrExt,
    pub subnet_mask: Ipv4AddrExt,
    pub kind: InterfaceKind,
    pub is_active: bool,
    pub is_loopback: bool,
}

pub struct SystemInterfaceProvider;

impl SystemInterfaceProvider {
    pub fn list() -> Result<Vec<InterfaceSummary>, PlatformError> {
        let interfaces = get_if_addrs()
            .map_err(|error| PlatformError::InterfaceEnumerationFailed(error.to_string()))?;
        let mut summaries = Vec::new();

        for interface in interfaces {
            let IfAddr::V4(address) = interface.addr else {
                continue;
            };
            let is_loopback = address.ip.is_loopback();
            let kind = if is_loopback {
                InterfaceKind::Loopback
            } else {
                linux::interface_kind_from_name_and_type(
                    &interface.name,
                    linux::read_sysfs_type(&interface.name).as_deref(),
                )
            };
            let is_active =
                !is_loopback && linux::read_operstate_active(&interface.name).unwrap_or(true);
            summaries.push(InterfaceSummary {
                id: interface.name.clone(),
                display_name: interface.name,
                ipv4_address: Ipv4AddrExt::from(address.ip.octets()),
                subnet_mask: Ipv4AddrExt::from(address.netmask.octets()),
                kind,
                is_active,
                is_loopback,
            });
        }

        summaries.sort_by(|left, right| {
            left.id
                .cmp(&right.id)
                .then(left.ipv4_address.cmp(&right.ipv4_address))
        });
        Ok(summaries)
    }
}

pub fn validate_interface_address(
    interfaces: &[InterfaceSummary],
    interface_id: &str,
    server_ip: Ipv4AddrExt,
) -> Result<(), PlatformError> {
    let Some(interface) = interfaces
        .iter()
        .find(|item| item.id == interface_id && item.is_active && !item.is_loopback)
    else {
        return Err(PlatformError::InterfaceNotFound(interface_id.to_string()));
    };

    if interface.ipv4_address != server_ip {
        return Err(PlatformError::InterfaceAddressMismatch {
            interface_id: interface_id.to_string(),
            expected: interface.ipv4_address,
            actual: server_ip,
        });
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ethernet(id: &str, address: &str) -> InterfaceSummary {
        InterfaceSummary {
            id: id.to_string(),
            display_name: id.to_string(),
            ipv4_address: address.parse().unwrap(),
            subnet_mask: "255.255.255.0".parse().unwrap(),
            kind: InterfaceKind::Ethernet,
            is_active: true,
            is_loopback: false,
        }
    }

    #[test]
    fn accepts_matching_interface_address() {
        let interfaces = [ethernet("eth0", "192.168.8.1")];
        validate_interface_address(&interfaces, "eth0", "192.168.8.1".parse().unwrap()).unwrap();
    }

    #[test]
    fn rejects_missing_interface_before_transport_check() {
        let interfaces = [ethernet("eth0", "192.168.8.1")];
        let error = validate_interface_address(&interfaces, "eth1", "192.168.8.1".parse().unwrap())
            .unwrap_err();
        assert_eq!(error.code().as_str(), "interface_not_found");
    }

    #[test]
    fn rejects_server_ip_that_is_not_on_selected_interface() {
        let interfaces = [ethernet("eth0", "192.168.8.1")];
        let error = validate_interface_address(&interfaces, "eth0", "192.168.9.1".parse().unwrap())
            .unwrap_err();
        assert_eq!(error.code().as_str(), "interface_address_changed");
    }
}
