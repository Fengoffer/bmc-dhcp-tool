use bmc_dhcp_core::{DhcpConfig, DiagnosticsReport, Ipv4AddrExt};
use bmc_dhcp_platform::{
    InterfaceSummary, SystemInterfaceProvider, check_udp_port, current_privilege_status,
    run_dhcp_service, transport_supported, validate_interface_address,
};
use clap::{Parser, Subcommand};
use serde::Serialize;
use std::fs;
use std::path::PathBuf;

#[derive(Debug, Parser)]
#[command(name = "bmc-dhcp")]
#[command(version)]
#[command(about = "跨平台 BMC 临时 DHCP 工具")]
struct Cli {
    #[arg(long, help = "列出可用网卡。Phase 1 只输出平台适配说明")]
    list_interfaces: bool,
    #[arg(long, global = true, help = "输出 JSON，便于后续 GUI 或自动化脚本调用")]
    json: bool,
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Debug, Subcommand)]
enum Command {
    Serve {
        #[arg(long)]
        interface: String,
        #[arg(long)]
        server_ip: Ipv4AddrExt,
        #[arg(long, default_value = "255.255.255.0")]
        subnet_mask: Ipv4AddrExt,
        #[arg(long)]
        pool_start: Ipv4AddrExt,
        #[arg(long)]
        pool_end: Ipv4AddrExt,
        #[arg(long, default_value_t = 3600)]
        lease_seconds: u32,
        #[arg(
            long,
            help = "Phase 1 必须使用 dry-run；真实 UDP transport 在后续阶段接入"
        )]
        dry_run: bool,
    },
    Diagnose {
        #[arg(long)]
        interface: String,
        #[arg(long)]
        output: PathBuf,
    },
}

#[derive(Debug, Serialize)]
struct ListInterfacesOutput {
    status: &'static str,
    interfaces: Vec<InterfaceSummary>,
    message: String,
}

#[derive(Debug, Serialize)]
struct ServeDryRunOutput {
    status: &'static str,
    interface_id: String,
    server_ip: Ipv4AddrExt,
    subnet_mask: Ipv4AddrExt,
    pool_start: Ipv4AddrExt,
    pool_end: Ipv4AddrExt,
    lease_seconds: u32,
}

#[derive(Debug, Serialize)]
struct ErrorOutput {
    code: &'static str,
    message: String,
}

fn main() {
    let cli = Cli::parse();
    if let Err(error) = run(cli) {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<(), String> {
    if cli.list_interfaces {
        return list_interfaces(cli.json);
    }

    match cli.command {
        Some(Command::Serve {
            interface,
            server_ip,
            subnet_mask,
            pool_start,
            pool_end,
            lease_seconds,
            dry_run,
        }) => serve_dry_run(
            cli.json,
            interface,
            server_ip,
            subnet_mask,
            pool_start,
            pool_end,
            lease_seconds,
            dry_run,
        ),
        Some(Command::Diagnose { interface, output }) => diagnose(interface, output),
        None => {
            let message = "请使用 --list-interfaces、serve 或 diagnose。".to_string();
            if cli.json {
                print_json(&ErrorOutput {
                    code: "invalid_argument",
                    message: message.clone(),
                })?;
            }
            Err(message)
        }
    }
}

fn list_interfaces(json: bool) -> Result<(), String> {
    let interfaces = SystemInterfaceProvider::list()
        .map_err(|error| format!("{}：{}", error.code().as_str(), error))?;
    let output = ListInterfacesOutput {
        status: "ok",
        message: format!("已读取 {} 个 IPv4 网卡地址。", interfaces.len()),
        interfaces,
    };
    if json {
        print_json(&output)?;
    } else {
        println!("{}", output.message);
        for item in output.interfaces {
            println!(
                "- {} {} / {} [{:?}]{}{}",
                item.id,
                item.ipv4_address,
                item.subnet_mask,
                item.kind,
                if item.is_active { "" } else { " 非活动" },
                if item.is_loopback { " loopback" } else { "" }
            );
        }
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn serve_dry_run(
    json: bool,
    interface: String,
    server_ip: Ipv4AddrExt,
    subnet_mask: Ipv4AddrExt,
    pool_start: Ipv4AddrExt,
    pool_end: Ipv4AddrExt,
    lease_seconds: u32,
    dry_run: bool,
) -> Result<(), String> {
    let config = DhcpConfig::new(
        interface,
        server_ip,
        subnet_mask,
        pool_start,
        pool_end,
        lease_seconds,
    )
    .map_err(|error| format!("{}：{}", error.code(), error))?;

    if !dry_run {
        return serve_real(config);
    }

    let output = ServeDryRunOutput {
        status: "ok",
        interface_id: config.interface_id.clone(),
        server_ip: config.server_ip,
        subnet_mask: config.subnet_mask,
        pool_start: config.pool.start,
        pool_end: config.pool.end,
        lease_seconds: config.lease_duration_seconds,
    };

    if json {
        print_json(&output)?;
    } else {
        println!("BMC DHCP dry-run 配置有效。");
        println!("安全提醒：只在隔离维护链路中启动 DHCP，不要在办公网或生产网使用。");
        println!("网卡：{}", output.interface_id);
        println!("本机 IP：{}", output.server_ip);
        println!("子网掩码：{}", output.subnet_mask);
        println!("地址池：{} - {}", output.pool_start, output.pool_end);
        println!("租约时间：{} 秒", output.lease_seconds);
    }
    Ok(())
}

fn serve_real(config: DhcpConfig) -> Result<(), String> {
    let interfaces = SystemInterfaceProvider::list()
        .map_err(|error| format!("{}：{}", error.code().as_str(), error))?;
    validate_interface_address(&interfaces, &config.interface_id, config.server_ip)
        .map_err(|error| format!("{}：{}", error.code().as_str(), error))?;

    if !transport_supported() {
        return Err("unsupported_platform：当前平台暂未启用真实 DHCP UDP transport；macOS 请继续使用现有 SwiftUI/helper 版本，Linux/Windows 请在对应系统上运行。".to_string());
    }

    let privilege = current_privilege_status();
    if !privilege.is_privileged {
        return Err(format!("{}：{}", privilege.code, privilege.recommendation));
    }

    let port = check_udp_port(67);
    if !port.available {
        return Err(format!("{}：{}", port.code, port.message));
    }

    println!("安全提醒：只在隔离维护链路中启动 DHCP，不要在办公网或生产网使用。");
    println!(
        "正在启动 DHCP：{} {} - {}",
        config.interface_id, config.pool.start, config.pool.end
    );
    run_dhcp_service(config).map_err(|error| format!("{}：{}", error.code().as_str(), error))
}

fn diagnose(interface: String, output: PathBuf) -> Result<(), String> {
    let interfaces = SystemInterfaceProvider::list()
        .map_err(|error| format!("{}：{}", error.code().as_str(), error))?;
    let matched_interface = interfaces
        .iter()
        .find(|item| item.id == interface)
        .map(|item| {
            format!(
                "{} / {} [{:?}]",
                item.ipv4_address, item.subnet_mask, item.kind
            )
        })
        .unwrap_or_else(|| "未在当前 IPv4 网卡列表中找到".to_string());
    let privilege = current_privilege_status();
    let port = check_udp_port(67);
    let report = DiagnosticsReport::new("bmc-dhcp", env!("CARGO_PKG_VERSION"))
        .with_line("阶段", "Phase 2/3 platform")
        .with_line("操作系统", std::env::consts::OS)
        .with_line("架构", std::env::consts::ARCH)
        .with_line("接口", interface.clone())
        .with_line("接口匹配", matched_interface)
        .with_line("平台网卡数量", interfaces.len().to_string())
        .with_line("权限代码", privilege.code)
        .with_line("权限状态", privilege.message)
        .with_line("权限建议", privilege.recommendation)
        .with_line("67/UDP 代码", port.code)
        .with_line("67/UDP", port.message)
        .with_line(
            "真实 UDP transport",
            if transport_supported() {
                "当前目标平台启用"
            } else {
                "当前目标平台未启用；Linux/Windows 构建启用"
            },
        );
    fs::write(&output, report.to_markdown())
        .map_err(|error| format!("无法写入诊断文件 {}：{error}", output.display()))?;
    println!("诊断文件已写入：{}", output.display());
    Ok(())
}

fn print_json<T: Serialize>(value: &T) -> Result<(), String> {
    let text = serde_json::to_string_pretty(value).map_err(|error| error.to_string())?;
    println!("{text}");
    Ok(())
}
