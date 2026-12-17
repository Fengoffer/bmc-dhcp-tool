pub mod error;
pub mod interfaces;
pub mod linux;
pub mod preflight;
pub mod runtime;

pub use error::{PlatformError, PlatformErrorCode};
pub use interfaces::{
    InterfaceKind, InterfaceSummary, SystemInterfaceProvider, validate_interface_address,
};
pub use preflight::{PortStatus, PrivilegeStatus, check_udp_port, current_privilege_status};
pub use runtime::{run_dhcp_service, transport_supported};
