use bmc_dhcp_core::Ipv4AddrExt;
use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Copy, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PlatformErrorCode {
    UnsupportedPlatform,
    InterfaceNotFound,
    InterfaceAddressMismatch,
    InterfaceEnumerationFailed,
    PermissionDenied,
    PortInUse,
    TransportFailed,
}

impl PlatformErrorCode {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::UnsupportedPlatform => "unsupported_platform",
            Self::InterfaceNotFound => "interface_not_found",
            Self::InterfaceAddressMismatch => "interface_address_changed",
            Self::InterfaceEnumerationFailed => "interface_enumeration_failed",
            Self::PermissionDenied => "permission_denied",
            Self::PortInUse => "port_in_use",
            Self::TransportFailed => "transport_failed",
        }
    }
}

#[derive(Debug, Error)]
pub enum PlatformError {
    #[error("当前平台暂不支持：{feature}")]
    UnsupportedPlatform { feature: &'static str },
    #[error("未找到可用网卡：{0}")]
    InterfaceNotFound(String),
    #[error("网卡 {interface_id} 当前 IPv4 是 {expected}，不是配置的 {actual}")]
    InterfaceAddressMismatch {
        interface_id: String,
        expected: Ipv4AddrExt,
        actual: Ipv4AddrExt,
    },
    #[error("读取网卡失败：{0}")]
    InterfaceEnumerationFailed(String),
    #[error("权限不足：{0}")]
    PermissionDenied(String),
    #[error("{0}/UDP 已被占用，可能已有 DHCP 服务正在运行")]
    PortInUse(u16),
    #[error("DHCP transport 失败：{0}")]
    TransportFailed(String),
}

impl PlatformError {
    pub const fn code(&self) -> PlatformErrorCode {
        match self {
            Self::UnsupportedPlatform { .. } => PlatformErrorCode::UnsupportedPlatform,
            Self::InterfaceNotFound(_) => PlatformErrorCode::InterfaceNotFound,
            Self::InterfaceAddressMismatch { .. } => PlatformErrorCode::InterfaceAddressMismatch,
            Self::InterfaceEnumerationFailed(_) => PlatformErrorCode::InterfaceEnumerationFailed,
            Self::PermissionDenied(_) => PlatformErrorCode::PermissionDenied,
            Self::PortInUse(_) => PlatformErrorCode::PortInUse,
            Self::TransportFailed(_) => PlatformErrorCode::TransportFailed,
        }
    }
}
