# DHCP 工具 · Windows 桌面版

Windows 10/11 x64 移植版使用 C# 5、WPF 和 .NET Framework 4.8。与仓库中的 SwiftUI 应用共用图标来源和 `Resources/VendorOUI.json`。Windows 桌面应用直接调用 WinSock 和 Windows IP Helper，独立于 `cross-platform/` 下的 Rust 命令行项目。修改版仍使用根目录的 [个人与非商业使用许可协议](../LICENSE)。

## 构建

在项目根目录打开 Windows PowerShell。编译器来自系统的 64 位 .NET Framework。编译程序、运行自动化测试并打包可一次完成。

```powershell
.\windows\build.ps1 -Package
```

- 仅编译使用 `build.ps1`，加 `-Test` 会同时运行测试和生成界面预览。
- 主程序输出至 `windows/build/DHCPTool.exe`，内嵌 XAML、图标和厂商库。
- 首次打包会获取 NSIS 3.12，并核对压缩包 SHA-256。离线构建时可先运行 `build.ps1 -Test`，再用 `package.ps1 -MakeNsis 'C:\Tools\NSIS\makensis.exe'` 指定已有编译器。
- `dist/windows/` 下包含 `DHCPTool-1.1.0-win-x64-Setup.exe`、`DHCPTool-1.1.0-win-x64-Portable.zip` 和校验清单。两个包使用相同的 EXE。分发时需保留 LICENSE 与使用说明。产物未进行代码签名。

## 验证

`build.ps1 -Test` 的 DHCP 收发测试仅使用 127.0.0.1 的临时高端口。冲突、设备重连和临时地址的添加与清理采用模拟数据。界面测试从同一份 XAML 渲染，图像保存在 `windows/build/Windows-*.png`。这些预览中的网卡、租约和设备为示例。

在没有安装此移植版、没有该版本个人配置的当前用户环境中，可运行成品测试。

```powershell
powershell.exe -NoProfile -STA -File .\windows\packaging\Test-Release.ps1
```

脚本校验 ZIP 与安装程序的摘要，在带中文和空格的独立测试目录中解压、安装、重新安装并卸载。它会创建并清理当前用户的测试快捷方式和卸载条目，检查同目录无关文件是否仍被保留。它还会启动两种成品、刷新网卡、切换页面、检查便携配置隔离。存在可选网卡时，只测试本地邻居表被动读取与停止，不会启动 DHCP、主动探测或变更网卡。

## 现场验收

请按[使用说明](使用说明.txt)在独立维护网卡和隔离交换机上验收。正式分发前记录 Windows 版本、网卡型号、BMC 固件、操作结果与脱敏后的诊断报告。

1. 为网卡配置 `192.168.8.1/24`，选择 `.50` 至 `.59`。用现有隔离测试设备占用 `.50`，确认 DHCP 能跳过冲突地址并与客户端完成 Offer 和 ACK。核对 IP、掩码、租期、网关与 DNS。
2. 依次接入两台 BMC，确认地址不同。分别用 0 和 5 分钟租期检查换线释放、重新接入与续约。停止后检查端口已释放。拔除 USB 网卡后，确认未切换到另一块网卡继续分配。
3. 使用已知固定地址的 BMC，核对主动探测结果和被动邻居表记录。管理员运行时检查临时地址在结束、手动停止和关闭窗口后三种情况下均移除。比较测试前后的 IPv4 配置。
4. 对照设备的实际管理页面检查复制 IP、HTTP 和 Shift+点击 HTTPS。核对导出报告中的租约、设备和状态记录。
5. 仅在隔离环境验证防火墙提示与 UDP 67 端口冲突提示。关闭应用后检查服务已停止，未留下系统后台服务。

## 与 Mac 版的差异

保留原版工作区和操作布局，使用 Windows 原生窗口边框和字体。工具在当前进程运行 DHCP，侧栏中的后台组件管理项不适用。网卡自动启用和临时地址默认关闭。主动识别限于所选有线链路的 ARP，额外网段需要管理员权限。被动模式读取 Windows 邻居表，不安装抓包驱动。仅凭 ARP 不能确定管理服务类型，租约表的类型提示则来自 DHCP 主机名和厂商标识。
