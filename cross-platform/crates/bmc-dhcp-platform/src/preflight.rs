use serde::{Deserialize, Serialize};
use std::io::ErrorKind;
use std::net::UdpSocket;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PrivilegeStatus {
    pub is_privileged: bool,
    pub code: &'static str,
    pub message: String,
    pub recommendation: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PortStatus {
    pub port: u16,
    pub available: bool,
    pub code: &'static str,
    pub message: String,
}

pub fn current_privilege_status() -> PrivilegeStatus {
    privilege_status_for(is_current_process_privileged())
}

fn privilege_status_for(is_privileged: bool) -> PrivilegeStatus {
    if is_privileged {
        PrivilegeStatus {
            is_privileged,
            code: "ok",
            message: "当前进程具备绑定低端口的权限。".to_string(),
            recommendation: "可以继续启动 DHCP 服务。".to_string(),
        }
    } else {
        PrivilegeStatus {
            is_privileged,
            code: "permission_denied",
            message: "当前进程可能没有绑定 67/UDP 的权限。".to_string(),
            recommendation: "Linux 请使用 sudo 或 setcap；Windows 请使用管理员身份运行。"
                .to_string(),
        }
    }
}

pub fn check_udp_port(port: u16) -> PortStatus {
    match UdpSocket::bind(("0.0.0.0", port)) {
        Ok(_) => PortStatus {
            port,
            available: true,
            code: "ok",
            message: format!("{port}/UDP 当前可绑定。"),
        },
        Err(error) => classify_port_bind_error(port, error.kind()),
    }
}

pub fn classify_port_bind_error(port: u16, kind: ErrorKind) -> PortStatus {
    match kind {
        ErrorKind::PermissionDenied => PortStatus {
            port,
            available: false,
            code: "permission_denied",
            message: format!("无法绑定 {port}/UDP，请使用管理员权限运行。"),
        },
        ErrorKind::AddrInUse => PortStatus {
            port,
            available: false,
            code: "port_in_use",
            message: format!("{port}/UDP 已被占用，可能已有 DHCP 服务正在运行。"),
        },
        _ => PortStatus {
            port,
            available: false,
            code: "transport_failed",
            message: format!("{port}/UDP 预检失败：{kind:?}。"),
        },
    }
}

#[cfg(unix)]
fn is_current_process_privileged() -> bool {
    unsafe { libc::geteuid() == 0 }
}

#[cfg(windows)]
fn is_current_process_privileged() -> bool {
    use std::ffi::c_void;
    use std::ptr;

    type Bool = i32;
    type Dword = u32;
    type Psid = *mut c_void;

    #[repr(C)]
    struct SidIdentifierAuthority {
        value: [u8; 6],
    }

    unsafe extern "system" {
        fn AllocateAndInitializeSid(
            identifier_authority: *const SidIdentifierAuthority,
            sub_authority_count: u8,
            sub_authority0: Dword,
            sub_authority1: Dword,
            sub_authority2: Dword,
            sub_authority3: Dword,
            sub_authority4: Dword,
            sub_authority5: Dword,
            sub_authority6: Dword,
            sub_authority7: Dword,
            sid: *mut Psid,
        ) -> Bool;
        fn CheckTokenMembership(
            token_handle: *mut c_void,
            sid_to_check: Psid,
            is_member: *mut Bool,
        ) -> Bool;
        fn FreeSid(sid: Psid) -> *mut c_void;
    }

    const SECURITY_NT_AUTHORITY: SidIdentifierAuthority = SidIdentifierAuthority {
        value: [0, 0, 0, 0, 0, 5],
    };
    const SECURITY_BUILTIN_DOMAIN_RID: Dword = 0x0000_0020;
    const DOMAIN_ALIAS_RID_ADMINS: Dword = 0x0000_0220;

    unsafe {
        let mut administrators_group: Psid = ptr::null_mut();
        let sid_ok = AllocateAndInitializeSid(
            &SECURITY_NT_AUTHORITY,
            2,
            SECURITY_BUILTIN_DOMAIN_RID,
            DOMAIN_ALIAS_RID_ADMINS,
            0,
            0,
            0,
            0,
            0,
            0,
            &mut administrators_group,
        );
        if sid_ok == 0 {
            return false;
        }

        let mut is_member: Bool = 0;
        let check_ok = CheckTokenMembership(ptr::null_mut(), administrators_group, &mut is_member);
        FreeSid(administrators_group);
        check_ok != 0 && is_member != 0
    }
}

#[cfg(not(any(unix, windows)))]
fn is_current_process_privileged() -> bool {
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_permission_denied_port_error() {
        let status = classify_port_bind_error(67, ErrorKind::PermissionDenied);
        assert_eq!(status.code, "permission_denied");
        assert!(!status.available);
    }

    #[test]
    fn classifies_addr_in_use_port_error() {
        let status = classify_port_bind_error(67, ErrorKind::AddrInUse);
        assert_eq!(status.code, "port_in_use");
        assert!(!status.available);
    }

    #[test]
    fn reports_privileged_status_message() {
        let status = privilege_status_for(true);
        assert_eq!(status.code, "ok");
        assert!(status.is_privileged);
        assert!(status.recommendation.contains("可以继续启动"));
    }

    #[test]
    fn reports_unprivileged_status_message() {
        let status = privilege_status_for(false);
        assert_eq!(status.code, "permission_denied");
        assert!(!status.is_privileged);
        assert!(status.recommendation.contains("管理员"));
    }
}
