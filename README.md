# DHCP 工具

通过隔离的有线链路给服务器 BMC 分配临时 IPv4 地址，或查找已设置固定地址的管理口。请勿在办公网、生产网或已有 DHCP 服务的网络中启动 DHCP。

| 系统 | 下载 1.1.0 | 使用方式 |
| --- | --- | --- |
| Windows 10/11 x64 | [安装版 EXE](https://github.com/Fengoffer/bmc-dhcp-tool/releases/download/v1.1.0-desktop/DHCPTool-1.1.0-win-x64-Setup.exe) | 按向导安装到当前用户目录 |
| Windows 10/11 x64 | [绿色版 ZIP](https://github.com/Fengoffer/bmc-dhcp-tool/releases/download/v1.1.0-desktop/DHCPTool-1.1.0-win-x64-Portable.zip) | 完整解压，运行 `DHCPTool.exe`，保留 `portable.flag` |
| macOS 13+ · Apple Silicon 和 Intel | [通用版 DMG](https://github.com/Fengoffer/bmc-dhcp-tool/releases/download/v1.1.0/DHCP.dmg) | 将应用拖入“应用程序” |

[查看桌面版发布说明](https://github.com/Fengoffer/bmc-dhcp-tool/releases/tag/v1.1.0-desktop) · [SHA-256 校验清单](https://github.com/Fengoffer/bmc-dhcp-tool/releases/download/v1.1.0-desktop/SHA256SUMS.txt)

## Windows 桌面版

Windows 移植版沿用 macOS 的 DHCP 分配和 IP 探测两个工作区。运行需要 .NET Framework 4.8 或更高版本。程序未进行代码签名。请先核对校验值。详见 [Windows 使用说明](windows/使用说明.txt) 和 [构建与验证](windows/README.md)。

Windows 版直接在应用内运行 DHCP。主动探测使用直连 ARP，被动监听读取本机邻居表。临时添加地址需要管理员权限。完整硬件链路仍需现场验证。

![Windows DHCP 分配界面](screenshots/windows-dhcp.png)

![Windows IP 探测界面，使用示例数据](screenshots/windows-discovery.png)

另有独立的 [Rust 跨平台命令行项目](cross-platform/README.md)，可用于开发与验证。

## macOS 版

DHCP 工具是一款面向 macOS 的中文图形化 BMC 临时地址工具。它适合服务器直连维护场景：Mac 通过有线网卡连接服务器 BMC 管理口，应用在隔离链路上提供临时 DHCP 地址分配，并辅助发现固定地址的 BMC。

从 [GitHub Releases](https://github.com/Fengoffer/bmc-dhcp-tool/releases/latest) 下载 `DHCP.dmg`。支持 macOS 13 及以上版本，Apple Silicon 和 Intel Mac 使用同一个安装包。

DHCP 分配界面：

![DHCP 分配界面](screenshots/dhcp-allocation.png)

IP 探测界面：

![IP 探测界面](screenshots/bmc-discovery.png)

## 支持功能

- 有线网卡识别：自动列出已配置 IPv4 的有线网卡，并在多 IP 网卡上按 IP 展示可选项。
- DHCP 地址分配：配置起始地址、结束地址、子网掩码、网关和 DNS，为 BMC 顺序分配 IPv4 地址。
- 租约观察：实时显示已分配的 BMC 地址、MAC 地址、租约时间和可执行操作。
- BMC 快捷操作：支持复制 BMC IP，并直接在浏览器中打开 BMC Web 页面。
- 启动前预检：启动 DHCP 前检查地址池与当前网卡配置，降低误配风险。
- IP 探测：提供主动扫描和被动监听两种模式，用于发现固定地址或未知地址段的 BMC。
- 临时探测地址：主动扫描时可临时为所选网卡添加常见 BMC 网段地址，停止后自动清理。
- 厂商识别：基于 OUI 数据辅助显示设备厂商信息。
- 现场步骤引导：界面左侧展示从选择网卡、设置地址池到打开 BMC 的操作进度。
- 诊断导出：可导出当前网卡、地址池、租约和运行日志，便于排查现场问题。
- 启用特权 Helper 的构建支持修复和卸载 DHCP 后台辅助服务。
- 在同一块有线网卡上换线时，DHCP 继续监听。可在停止服务后修改租期，应用会保存设置。

### 用一根网线轮流连接多台服务器

先给 Mac 的有线网卡配置固定 IPv4 地址，例如 `192.168.8.1/24`。即使对端还没有接线，也可以选中该网卡。新配置的租期默认为 `0` 分钟，工具检测到断线后立即释放服务端记录，在线时向设备下发 60 分钟租期。已保存的非零设置会保留。

如果准备轮流维护 10 台机器，可把租期设为 `5` 分钟，地址池设为 `192.168.8.50` 到 `192.168.8.59`。依次接入 A、B、C 时，工具按顺序选择空闲地址，跳过已占用或无法确认的地址。切回 A 时，工具通过网卡上的新 ARP 响应或 A 发来的 DHCP 请求核实原设备，确认后从当前时间再保留 5 分钟。其他设备的到期时间不变。设备自身的租期随 DHCP 确认报文更新。如果管理口拔线后清除了 IP，仍需等它发起 DHCP 请求。

若上次使用的网卡尚未出现，应用会保留原来的起止地址。等这张网卡和保存的 IPv4 地址出现后可恢复配置，也可以手动选择其他网卡。系统掩码改变后，如果原来的自定义范围已经越界，先调整范围再启动。

排查分配慢时，可以对比日志中从网线接通到收到首个 DHCP 请求的用时，以及后续 Offer 和 ACK 的时间。首次探测超时或发送回复失败时，工具会在后台有限重试。探测超时不会被当作地址可用，拔线会取消旧请求。

## 应用架构

项目使用 SwiftPM 组织，目标平台为 macOS 13+，界面层使用 SwiftUI，后台 DHCP 服务通过独立 Helper 承载。

```mermaid
flowchart LR
    UI["DHCPToolApp\nSwiftUI 单窗口界面"] --> AppCore["DHCPToolAppCore\n配置、预检、状态、诊断"]
    AppCore --> Shared["DHCPToolShared\n模型、IPv4、XPC 协议"]
    AppCore --> Discovery["BMCDiscoveryCore\n主动扫描、被动监听、结果聚合"]
    AppCore --> Helper["DHCPHelper\n后台辅助服务 / XPC"]
    Helper --> Server["DHCPServerCore\nDHCP 报文、租约、UDP 服务"]
    Server --> Shared
    Discovery --> Shared
```

主要模块：

- `DHCPToolApp`：macOS 图形界面入口，负责主窗口、导航、租约表格、探测界面和用户操作。
- `DHCPToolAppCore`：应用状态管理、网卡发现、地址池预检、设置持久化、Helper 通信和诊断导出。
- `DHCPToolShared`：跨进程共享的数据模型、IPv4 地址类型、地址池计算和 XPC 协议。
- `DHCPServerCore`：DHCP 报文编解码、响应引擎、租约分配和 UDP 服务运行逻辑。
- `BMCDiscoveryCore`：常见 BMC 地址扫描、ARP/IPv4 被动监听、临时网卡别名管理和结果去重。
- `DHCPHelper`：后台辅助进程，承载需要系统权限的 DHCP 服务启动、停止和事件回传。
- `DHCPToolTests`：项目自带的可执行测试入口，覆盖 DHCP、网卡、探测、诊断和打包关键路径。

## 安装使用

1. 打开下载的 `DHCP.dmg`。升级时先停止 DHCP 并退出旧版。
2. 将 `DHCP 工具.app` 拖入 `Applications`。
3. 用网线将 Mac 有线网卡连接到服务器 BMC 管理口，建议保持链路隔离。
4. 打开应用，选择带 IPv4 地址的有线网卡。
5. 确认地址池起始地址、结束地址、子网掩码、网关和 DNS。
6. 点击“启动 DHCP”，等待 BMC 发起 DHCP 请求。
7. 在“已分配的 BMC 地址”列表中复制 IP，或点击浏览器按钮打开 BMC Web 页面。
8. 完成维护后点击“停止 DHCP”，或直接退出应用，服务会自动停止。

如果 BMC 已经配置固定 IP，可以切换到“IP 探测”：

1. 选择同一条有线链路的网卡。
2. 选择“主动扫描”或“被动监听”。
3. 主动扫描会尝试常见 BMC 网段；被动监听会读取 ARP 线索并监听本机可见流量。
4. 在探测结果中复制 IP 或直接打开浏览器。

## 权限说明

v1.1.0 公开包使用本地 ad-hoc 签名，未经 Apple 公证。首次打开时 macOS 可能提示无法验证开发者。请从本仓库的 Releases 下载，并核对发布页列出的 SHA-256。

这个版本在应用进程内运行 DHCP，无需注册后台 Helper。如果之前用过带 Helper 的版本，升级后也不会调用旧 Helper。绑定 UDP 67、刷新邻居缓存或临时添加网卡地址时，系统可能要求管理员权限。若出现权限错误，请退出应用，确认安装包来源和校验值后，在终端以管理员权限运行已安装的应用，维护完成后退出。

```bash
sudo "/Applications/DHCP 工具.app/Contents/MacOS/DHCPToolApp"
```

请只在隔离维护链路中使用本工具，不要在办公网、生产网或已有 DHCP 服务的网络中启动 DHCP。

## 从源码运行

要求：

- macOS 13 或更新版本
- Xcode Command Line Tools
- Swift 5.9 或兼容工具链

运行测试：

```bash
swift run DHCPToolTests
```

打开开发版界面：

```bash
swift run DHCPToolApp
```

需要完整 DHCP 服务或主动探测临时网卡地址时：

```bash
sudo swift run DHCPToolApp
```

单独构建应用和 Helper：

```bash
swift build --product DHCPToolApp
swift build --product DHCPHelper
```

## 打包

生成 `.app` 和 `.dmg`：

```bash
./scripts/package-macos-app.sh
```

如需同时支持 Apple Silicon 和 Intel Mac，使用双架构构建。发布到 GitHub Releases 时将磁盘映像命名为 `DHCP.dmg`。

```bash
UNIVERSAL=1 ./scripts/package-macos-app.sh
```

默认输出：

- `dist/DHCP 工具.app`
- `dist/DHCP工具.dmg`

默认构建不启用特权 Helper，并使用本机 ad-hoc 签名。启用特权 Helper 时必须让 App 与 Helper 使用同一个有效的 Apple Developer 团队签名：

```bash
USE_PRIVILEGED_HELPER=1 \
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
./scripts/package-macos-app.sh
```

脚本会拒绝以 `CODE_SIGN_IDENTITY=-` 或 `SKIP_CODESIGN=1` 打包特权 Helper。仅隔离开发环境可显式设置 `ALLOW_INSECURE_PRIVILEGED_ADHOC_SIGNING=1` 绕过打包门禁；没有 Team ID 或显式 `DHCP_HELPER_CLIENT_REQUIREMENT` 时，Helper 仍会拒绝所有 XPC 连接。

如果只在自己的隔离测试 Mac 上使用，并且需要恢复普通双击 App 后由后台 Helper 承载 DHCP 的体验，可以显式生成本机 ad-hoc Helper 包：

```bash
USE_PRIVILEGED_HELPER=1 \
CODE_SIGN_IDENTITY=- \
ALLOW_INSECURE_PRIVILEGED_ADHOC_SIGNING=1 \
DHCP_HELPER_CLIENT_REQUIREMENT='identifier "com.dhcp-tool.app"' \
./scripts/package-macos-app.sh
```

该 requirement 只按 Bundle Identifier 限制客户端，安全性弱于 Developer ID 团队签名，仅用于受控本机测试，不应公开分发。

## 许可证

本项目采用自定义非商业许可协议。允许个人使用、学习、研究和非商业二次开发；未经项目版权所有者书面许可，禁止将本项目或其衍生作品用于任何商业目的。完整条款见 [`LICENSE`](LICENSE)。
