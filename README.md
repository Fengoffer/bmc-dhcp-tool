# DHCP 工具

DHCP 工具是一款面向 macOS 的中文图形化 BMC 临时地址工具。它适合服务器直连维护场景：Mac 通过有线网卡连接服务器 BMC 管理口，应用在隔离链路上提供临时 DHCP 地址分配，并辅助发现固定地址的 BMC。

已打包软件包请在 [GitHub Releases](https://github.com/Fengoffer/bmc-dhcp-tool/releases) 下载 `DHCP.dmg`。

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
- 后台服务维护：支持修复、卸载 DHCP 后台辅助服务。
- 生命周期保护：应用退出、网卡断开、系统休眠等情况下会停止 DHCP 服务或清理临时状态。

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

1. 从 [GitHub Releases](https://github.com/Fengoffer/bmc-dhcp-tool/releases) 下载 `DHCP.dmg`。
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

DHCP 服务需要绑定 67/UDP，主动探测可能需要临时添加网卡地址，因此完整功能需要管理员权限或已安装的后台 Helper。没有权限时，应用仍可打开界面、编辑配置和进行部分可达网段探测，但 DHCP 启动或临时地址添加可能失败。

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

默认输出：

- `dist/DHCP 工具.app`
- `dist/DHCP工具.dmg`

默认使用本机 ad-hoc 签名。需要 Apple Developer 证书签名时：

```bash
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/package-macos-app.sh
```

## 许可证

本项目采用自定义非商业许可协议。允许个人使用、学习、研究和非商业二次开发；未经项目版权所有者书面许可，禁止将本项目或其衍生作品用于任何商业目的。完整条款见 [`LICENSE`](LICENSE)。
