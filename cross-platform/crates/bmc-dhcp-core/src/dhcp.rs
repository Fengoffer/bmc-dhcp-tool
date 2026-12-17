use crate::config::DhcpConfig;
use crate::ipv4::Ipv4AddrExt;
use crate::lease::{DhcpLease, LeaseError, LeaseStore};
use serde::{Deserialize, Serialize};
use thiserror::Error;

const DHCP_MAGIC_COOKIE: [u8; 4] = [99, 130, 83, 99];
const BOOTP_FIXED_LEN: usize = 236;
const DHCP_HEADER_LEN: usize = 240;

#[derive(Debug, Copy, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DhcpMessageType {
    Discover,
    Offer,
    Request,
    Ack,
    Nak,
}

impl DhcpMessageType {
    fn option_value(self) -> u8 {
        match self {
            Self::Discover => 1,
            Self::Offer => 2,
            Self::Request => 3,
            Self::Ack => 5,
            Self::Nak => 6,
        }
    }

    fn from_option_value(value: u8) -> Result<Self, DhcpError> {
        match value {
            1 => Ok(Self::Discover),
            2 => Ok(Self::Offer),
            3 => Ok(Self::Request),
            5 => Ok(Self::Ack),
            6 => Ok(Self::Nak),
            _ => Err(DhcpError::UnsupportedMessageType(value)),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DhcpPacket {
    pub message_type: DhcpMessageType,
    pub transaction_id: u32,
    pub client_mac_address: String,
    pub yiaddr: Option<Ipv4AddrExt>,
    pub server_identifier: Option<Ipv4AddrExt>,
    pub subnet_mask: Option<Ipv4AddrExt>,
    pub lease_duration_seconds: Option<u32>,
    pub requested_ip_address: Option<Ipv4AddrExt>,
    pub host_name: Option<String>,
    pub vendor_class_identifier: Option<String>,
}

impl DhcpPacket {
    pub fn discover(client_mac_address: &str) -> Self {
        Self {
            message_type: DhcpMessageType::Discover,
            transaction_id: 0x1234_5678,
            client_mac_address: client_mac_address.to_string(),
            yiaddr: None,
            server_identifier: None,
            subnet_mask: None,
            lease_duration_seconds: None,
            requested_ip_address: None,
            host_name: None,
            vendor_class_identifier: None,
        }
    }

    pub fn request(client_mac_address: &str, requested_ip_address: Ipv4AddrExt) -> Self {
        Self {
            message_type: DhcpMessageType::Request,
            requested_ip_address: Some(requested_ip_address),
            ..Self::discover(client_mac_address)
        }
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, DhcpError> {
        if bytes.len() < DHCP_HEADER_LEN {
            return Err(DhcpError::PacketTooShort);
        }
        if bytes[BOOTP_FIXED_LEN..DHCP_HEADER_LEN] != DHCP_MAGIC_COOKIE {
            return Err(DhcpError::MissingMagicCookie);
        }

        let transaction_id = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
        let client_mac_address = format_mac(&bytes[28..34]);
        let mut message_type = None;
        let mut requested_ip_address = None;
        let mut host_name = None;
        let mut vendor_class_identifier = None;

        let mut index = DHCP_HEADER_LEN;
        while index < bytes.len() {
            let code = bytes[index];
            index += 1;
            if code == 255 {
                break;
            }
            if code == 0 {
                continue;
            }
            if index >= bytes.len() {
                return Err(DhcpError::MalformedOption(code));
            }
            let len = bytes[index] as usize;
            index += 1;
            if index + len > bytes.len() {
                return Err(DhcpError::MalformedOption(code));
            }
            let data = &bytes[index..index + len];
            index += len;

            match code {
                12 => host_name = Some(String::from_utf8_lossy(data).trim().to_string()),
                50 if len == 4 => {
                    requested_ip_address =
                        Some(Ipv4AddrExt::from([data[0], data[1], data[2], data[3]]));
                }
                53 if len == 1 => message_type = Some(DhcpMessageType::from_option_value(data[0])?),
                60 => {
                    vendor_class_identifier = Some(String::from_utf8_lossy(data).trim().to_string())
                }
                _ => {}
            }
        }

        Ok(Self {
            message_type: message_type.ok_or(DhcpError::MissingMessageType)?,
            transaction_id,
            client_mac_address,
            yiaddr: None,
            server_identifier: None,
            subnet_mask: None,
            lease_duration_seconds: None,
            requested_ip_address,
            host_name: empty_to_none(host_name),
            vendor_class_identifier: empty_to_none(vendor_class_identifier),
        })
    }

    pub fn encode(&self) -> Vec<u8> {
        let mut bytes = vec![0_u8; DHCP_HEADER_LEN];
        bytes[0] = 2;
        bytes[1] = 1;
        bytes[2] = 6;
        bytes[4..8].copy_from_slice(&self.transaction_id.to_be_bytes());
        bytes[10] = 0x80;
        let yiaddr = self.yiaddr.unwrap_or_else(|| Ipv4AddrExt::from_u32(0));
        bytes[16..20].copy_from_slice(&yiaddr.octets());
        if let Some(server_identifier) = self.server_identifier {
            bytes[20..24].copy_from_slice(&server_identifier.octets());
        }
        let mac = parse_mac(&self.client_mac_address).unwrap_or([0; 6]);
        bytes[28..34].copy_from_slice(&mac);
        bytes[BOOTP_FIXED_LEN..DHCP_HEADER_LEN].copy_from_slice(&DHCP_MAGIC_COOKIE);

        push_option(&mut bytes, 53, &[self.message_type.option_value()]);
        if let Some(subnet_mask) = self.subnet_mask {
            push_option(&mut bytes, 1, &subnet_mask.octets());
        }
        if let Some(lease_duration_seconds) = self.lease_duration_seconds {
            push_option(&mut bytes, 51, &lease_duration_seconds.to_be_bytes());
        }
        if let Some(server_identifier) = self.server_identifier {
            push_option(&mut bytes, 54, &server_identifier.octets());
        }
        bytes.push(255);
        bytes
    }

    pub fn option_codes(encoded: &[u8]) -> Vec<u8> {
        if encoded.len() < DHCP_HEADER_LEN {
            return Vec::new();
        }
        let mut codes = Vec::new();
        let mut index = DHCP_HEADER_LEN;
        while index < encoded.len() {
            let code = encoded[index];
            index += 1;
            if code == 255 {
                break;
            }
            if code == 0 {
                continue;
            }
            if index >= encoded.len() {
                break;
            }
            let len = encoded[index] as usize;
            index += 1 + len;
            codes.push(code);
        }
        codes
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DhcpResponse {
    pub message_type: DhcpMessageType,
    pub packet: DhcpPacket,
    pub lease: Option<DhcpLease>,
}

pub struct DhcpResponseEngine {
    config: DhcpConfig,
    leases: LeaseStore,
}

impl DhcpResponseEngine {
    pub fn new(config: DhcpConfig) -> Self {
        Self {
            leases: LeaseStore::new(config.clone()),
            config,
        }
    }

    pub fn handle(&mut self, packet: &DhcpPacket) -> Result<DhcpResponse, DhcpError> {
        match packet.message_type {
            DhcpMessageType::Discover => {
                let lease = self.leases.assign(
                    &packet.client_mac_address,
                    packet.host_name.clone(),
                    packet.vendor_class_identifier.clone(),
                )?;
                Ok(self.response(packet, DhcpMessageType::Offer, Some(lease)))
            }
            DhcpMessageType::Request => {
                let requested = packet
                    .requested_ip_address
                    .ok_or(DhcpError::MissingRequestedIp)?;
                if !self.config.pool.contains(requested) {
                    return Ok(self.response(packet, DhcpMessageType::Nak, None));
                }
                let lease = self.leases.assign_requested(
                    &packet.client_mac_address,
                    requested,
                    packet.host_name.clone(),
                    packet.vendor_class_identifier.clone(),
                )?;
                Ok(self.response(packet, DhcpMessageType::Ack, Some(lease)))
            }
            other => Err(DhcpError::UnsupportedServerInput(other)),
        }
    }

    fn response(
        &self,
        request: &DhcpPacket,
        message_type: DhcpMessageType,
        lease: Option<DhcpLease>,
    ) -> DhcpResponse {
        let packet = DhcpPacket {
            message_type,
            transaction_id: request.transaction_id,
            client_mac_address: request.client_mac_address.clone(),
            yiaddr: lease.as_ref().map(|lease| lease.assigned_address),
            server_identifier: Some(self.config.server_ip),
            subnet_mask: Some(self.config.subnet_mask),
            lease_duration_seconds: Some(self.config.lease_duration_seconds),
            requested_ip_address: request.requested_ip_address,
            host_name: request.host_name.clone(),
            vendor_class_identifier: request.vendor_class_identifier.clone(),
        };
        DhcpResponse {
            message_type,
            packet,
            lease,
        }
    }
}

#[derive(Debug, Error)]
pub enum DhcpError {
    #[error("DHCP 报文长度不足")]
    PacketTooShort,
    #[error("DHCP 报文缺少 magic cookie")]
    MissingMagicCookie,
    #[error("DHCP 报文缺少消息类型")]
    MissingMessageType,
    #[error("DHCP 选项格式错误：{0}")]
    MalformedOption(u8),
    #[error("不支持的 DHCP 消息类型：{0}")]
    UnsupportedMessageType(u8),
    #[error("服务端不能处理该 DHCP 消息类型：{0:?}")]
    UnsupportedServerInput(DhcpMessageType),
    #[error("DHCP Request 缺少请求 IP")]
    MissingRequestedIp,
    #[error(transparent)]
    Lease(#[from] LeaseError),
}

impl DhcpError {
    pub const fn code(&self) -> &'static str {
        match self {
            Self::PacketTooShort
            | Self::MissingMagicCookie
            | Self::MissingMessageType
            | Self::MalformedOption(_)
            | Self::UnsupportedMessageType(_) => "packet_decode_failed",
            Self::UnsupportedServerInput(_) | Self::MissingRequestedIp => "invalid_argument",
            Self::Lease(error) => error.code(),
        }
    }
}

fn push_option(bytes: &mut Vec<u8>, code: u8, data: &[u8]) {
    bytes.push(code);
    bytes.push(data.len() as u8);
    bytes.extend_from_slice(data);
}

fn parse_mac(value: &str) -> Result<[u8; 6], DhcpError> {
    let parts: Vec<&str> = value.split(':').collect();
    if parts.len() != 6 {
        return Err(DhcpError::MalformedOption(0));
    }
    let mut bytes = [0_u8; 6];
    for (index, part) in parts.iter().enumerate() {
        bytes[index] = u8::from_str_radix(part, 16).map_err(|_| DhcpError::MalformedOption(0))?;
    }
    Ok(bytes)
}

fn format_mac(bytes: &[u8]) -> String {
    bytes
        .iter()
        .map(|byte| format!("{byte:02X}"))
        .collect::<Vec<_>>()
        .join(":")
}

fn empty_to_none(value: Option<String>) -> Option<String> {
    value.and_then(|item| if item.is_empty() { None } else { Some(item) })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lease::test_config;

    #[test]
    fn encodes_offer_without_router_or_dns_options() {
        let config = test_config();
        let packet = DhcpPacket::discover("AA:BB:CC:00:00:01");
        let mut engine = DhcpResponseEngine::new(config);
        let response = engine.handle(&packet).unwrap();
        let encoded = response.packet.encode();
        let option_codes = DhcpPacket::option_codes(&encoded);
        assert!(option_codes.contains(&53));
        assert!(!option_codes.contains(&3));
        assert!(!option_codes.contains(&6));
    }

    #[test]
    fn discover_produces_offer() {
        let config = test_config();
        let packet = DhcpPacket::discover("AA:BB:CC:00:00:01");
        let mut engine = DhcpResponseEngine::new(config);
        let response = engine.handle(&packet).unwrap();
        assert_eq!(response.message_type, DhcpMessageType::Offer);
        assert_eq!(
            response.lease.unwrap().assigned_address.to_string(),
            "192.168.8.50"
        );
    }

    #[test]
    fn request_inside_pool_produces_ack() {
        let config = test_config();
        let packet = DhcpPacket::request("AA:BB:CC:00:00:01", "192.168.8.51".parse().unwrap());
        let mut engine = DhcpResponseEngine::new(config);
        let response = engine.handle(&packet).unwrap();
        assert_eq!(response.message_type, DhcpMessageType::Ack);
        assert_eq!(
            response.lease.unwrap().assigned_address.to_string(),
            "192.168.8.51"
        );
    }

    #[test]
    fn request_outside_pool_produces_nak() {
        let config = test_config();
        let packet = DhcpPacket::request("AA:BB:CC:00:00:01", "192.168.9.51".parse().unwrap());
        let mut engine = DhcpResponseEngine::new(config);
        let response = engine.handle(&packet).unwrap();
        assert_eq!(response.message_type, DhcpMessageType::Nak);
        assert!(response.lease.is_none());
    }

    #[test]
    fn decodes_minimal_discover() {
        let encoded = DhcpPacket::discover("AA:BB:CC:00:00:01").encode_as_client_for_test();
        let decoded = DhcpPacket::decode(&encoded).unwrap();
        assert_eq!(decoded.message_type, DhcpMessageType::Discover);
        assert_eq!(decoded.client_mac_address, "AA:BB:CC:00:00:01");
    }

    trait TestEncode {
        fn encode_as_client_for_test(&self) -> Vec<u8>;
    }

    impl TestEncode for DhcpPacket {
        fn encode_as_client_for_test(&self) -> Vec<u8> {
            let mut bytes = self.encode();
            bytes[0] = 1;
            bytes
        }
    }
}
