use serde_json::Value;
use std::fs;
use std::path::PathBuf;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

fn bmc_dhcp() -> Command {
    Command::new(env!("CARGO_BIN_EXE_bmc-dhcp"))
}

fn workspace_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(2)
        .expect("workspace root")
        .to_path_buf()
}

#[test]
fn dry_run_json_outputs_stable_config_fields() {
    let output = bmc_dhcp()
        .args([
            "serve",
            "--interface",
            "eth0",
            "--server-ip",
            "192.168.8.1",
            "--subnet-mask",
            "255.255.255.0",
            "--pool-start",
            "192.168.8.50",
            "--pool-end",
            "192.168.8.254",
            "--dry-run",
            "--json",
        ])
        .output()
        .expect("run bmc-dhcp dry-run");

    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let json: Value = serde_json::from_slice(&output.stdout).expect("valid json");
    assert_eq!(json["status"], "ok");
    assert_eq!(json["interface_id"], "eth0");
    assert_eq!(json["pool_start"], "192.168.8.50");
    assert_eq!(json["pool_end"], "192.168.8.254");
}

#[test]
fn version_command_reports_package_version() {
    let output = bmc_dhcp()
        .arg("--version")
        .output()
        .expect("run bmc-dhcp --version");

    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(
        stdout.contains(env!("CARGO_PKG_VERSION")),
        "unexpected stdout: {stdout}"
    );
}

#[test]
fn real_serve_rejects_missing_interface_before_transport_check() {
    let output = bmc_dhcp()
        .args([
            "serve",
            "--interface",
            "definitely-not-a-real-interface",
            "--server-ip",
            "192.168.8.1",
            "--subnet-mask",
            "255.255.255.0",
            "--pool-start",
            "192.168.8.50",
            "--pool-end",
            "192.168.8.254",
        ])
        .output()
        .expect("run bmc-dhcp real serve");

    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("interface_not_found"),
        "unexpected stderr: {stderr}"
    );
}

#[test]
fn real_serve_rejects_server_ip_not_on_selected_interface() {
    let list_output = bmc_dhcp()
        .args(["--list-interfaces", "--json"])
        .output()
        .expect("run bmc-dhcp list interfaces");
    assert!(
        list_output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&list_output.stderr)
    );
    let json: Value = serde_json::from_slice(&list_output.stdout).expect("valid json");
    let Some(interface_id) = json["interfaces"].as_array().and_then(|interfaces| {
        interfaces.iter().find_map(|interface| {
            if interface["is_active"].as_bool() == Some(true)
                && interface["is_loopback"].as_bool() == Some(false)
            {
                interface["id"].as_str().map(str::to_string)
            } else {
                None
            }
        })
    }) else {
        return;
    };

    let output = bmc_dhcp()
        .args([
            "serve",
            "--interface",
            &interface_id,
            "--server-ip",
            "203.0.113.1",
            "--subnet-mask",
            "255.255.255.0",
            "--pool-start",
            "203.0.113.50",
            "--pool-end",
            "203.0.113.254",
        ])
        .output()
        .expect("run bmc-dhcp real serve");

    assert!(!output.status.success());
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("interface_address_changed"),
        "unexpected stderr: {stderr}"
    );
}

#[test]
fn diagnose_report_includes_platform_and_preflight_codes() {
    let report_path = std::env::temp_dir().join(format!(
        "bmc-dhcp-diagnose-{}.md",
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("system time after epoch")
            .as_nanos()
    ));
    let output = bmc_dhcp()
        .args([
            "diagnose",
            "--interface",
            "definitely-not-a-real-interface",
            "--output",
            report_path.to_str().expect("utf8 report path"),
        ])
        .output()
        .expect("run bmc-dhcp diagnose");

    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let markdown = fs::read_to_string(&report_path).expect("read diagnose report");
    let _ = fs::remove_file(&report_path);
    for expected in [
        "操作系统",
        "架构",
        "权限代码",
        "67/UDP 代码",
        "真实 UDP transport",
    ] {
        assert!(
            markdown.contains(expected),
            "diagnose report should contain {expected}"
        );
    }
}

#[test]
fn linux_tarball_script_packages_validation_docs() {
    let script_path = workspace_root().join("packaging/linux/package-tarball.sh");
    let script = fs::read_to_string(script_path).expect("read package script");
    assert!(
        script.contains("hardware-validation.md"),
        "Linux tarball must include the hardware validation checklist"
    );
    assert!(
        script.contains("validate-linux-host.sh"),
        "Linux tarball must include the host validation script"
    );
}

#[test]
fn linux_installer_scripts_package_binary_docs_and_validation_script() {
    for script_name in ["package-deb.sh", "package-rpm.sh"] {
        let script_path = workspace_root().join("packaging/linux").join(script_name);
        let script = fs::read_to_string(script_path).expect("read Linux installer script");
        for expected in [
            "/usr/bin/bmc-dhcp",
            "hardware-validation.md",
            "validate-linux-host.sh",
        ] {
            assert!(
                script.contains(expected),
                "{script_name} should contain {expected}"
            );
        }
    }
}

#[test]
fn linux_deb_script_uses_portable_ar_archive_order() {
    let script_path = workspace_root().join("packaging/linux/package-deb.sh");
    let script = fs::read_to_string(script_path).expect("read deb package script");
    assert!(
        script.contains("ar -qS"),
        "macOS ar must not inject a symbol table into deb archives"
    );
    assert!(
        script.contains("debian-binary control.tar.gz data.tar.gz"),
        "deb members must be written in Debian package order"
    );
}

#[test]
fn rpm_script_uses_rust_packager_for_cross_host_builds() {
    let script_path = workspace_root().join("packaging/linux/package-rpm.sh");
    let script = fs::read_to_string(script_path).expect("read rpm package script");
    assert!(
        script.contains("cargo generate-rpm"),
        "RPM packaging should not depend on host rpmbuild accepting Linux target arches"
    );
    assert!(
        script.contains("--payload-compress gzip"),
        "RPM payload should use broadly compatible compression"
    );
}

#[test]
fn windows_zip_script_packages_validation_docs() {
    let script_path = workspace_root().join("packaging/windows/package-zip.sh");
    let script = fs::read_to_string(script_path).expect("read Windows package script");
    assert!(
        script.contains("hardware-validation.md"),
        "Windows zip must include the hardware validation checklist"
    );
    assert!(
        script.contains("Validate-WindowsHost.ps1"),
        "Windows zip must include the host validation script"
    );
    assert!(
        script.contains("EXE_ARTIFACT"),
        "Windows packaging should also copy a standalone versioned .exe to dist"
    );
}

#[test]
fn release_matrix_lists_linux_and_windows_targets() {
    let script_path = workspace_root().join("scripts/package-release-matrix.sh");
    let output = Command::new("bash")
        .arg(script_path)
        .arg("--list-targets")
        .output()
        .expect("run release matrix target listing");
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    for expected in [
        "x86_64-unknown-linux-gnu",
        "aarch64-unknown-linux-gnu",
        "loongarch64-unknown-linux-gnu",
        "x86_64-unknown-linux-musl",
        "x86_64-pc-windows-msvc",
        "aarch64-pc-windows-msvc",
    ] {
        assert!(stdout.contains(expected), "missing target {expected}");
    }
}

#[test]
fn release_matrix_reports_installed_target_status() {
    let script_path = workspace_root().join("scripts/package-release-matrix.sh");
    let output = Command::new("bash")
        .arg(script_path)
        .arg("--check-targets")
        .output()
        .expect("run release matrix target status");
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(stdout.contains("installed") || stdout.contains("missing"));
}

#[test]
fn linux_host_validation_script_checks_safe_preflight_paths() {
    let script_path = workspace_root().join("scripts/validate-linux-host.sh");
    let script = fs::read_to_string(script_path).expect("read Linux validation script");
    for expected in [
        "--list-interfaces --json",
        "--dry-run",
        "--json",
        "interface_not_found",
        "diagnose",
        "manifest.json",
        "validation-summary.md",
        "support-bundle.tar.gz",
    ] {
        assert!(
            script.contains(expected),
            "Linux validation script should contain {expected}"
        );
    }
}

#[test]
fn windows_host_validation_script_checks_safe_preflight_paths() {
    let script_path = workspace_root().join("scripts/Validate-WindowsHost.ps1");
    let script = fs::read_to_string(script_path).expect("read Windows validation script");
    for expected in [
        "--list-interfaces",
        "--dry-run",
        "interface_not_found",
        "diagnose",
        "manifest.json",
        "validation-summary.md",
        "support-bundle.zip",
    ] {
        assert!(
            script.contains(expected),
            "Windows validation script should contain {expected}"
        );
    }
}

#[test]
fn release_verify_script_covers_core_checks() {
    let script_path = workspace_root().join("scripts/verify-release.sh");
    let script = fs::read_to_string(script_path).expect("read release verify script");
    for expected in [
        "cargo fmt --check",
        "cargo test",
        "--list-interfaces --json",
        "--dry-run --json",
        "packaging/linux/package-tarball.sh",
        "packaging/linux/package-deb.sh",
        "packaging/linux/package-rpm.sh",
        "packaging/windows/package-zip.sh",
        "scripts/package-release-matrix.sh --check",
        "scripts/package-release-matrix.sh --check-targets",
        "scripts/validate-linux-host.sh",
        "scripts/Validate-WindowsHost.ps1",
    ] {
        assert!(
            script.contains(expected),
            "release verify script should contain {expected}"
        );
    }
}

#[test]
fn package_scripts_can_use_zigbuild_for_cross_targets() {
    for script_path in [
        workspace_root().join("packaging/linux/package-tarball.sh"),
        workspace_root().join("packaging/linux/package-deb.sh"),
        workspace_root().join("packaging/linux/package-rpm.sh"),
        workspace_root().join("packaging/windows/package-zip.sh"),
    ] {
        let script = fs::read_to_string(&script_path).expect("read package script");
        assert!(
            script.contains("cargo zigbuild"),
            "{} should use cargo-zigbuild when cross-building",
            script_path.display()
        );
    }
}
