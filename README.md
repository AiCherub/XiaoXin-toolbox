# XiaoXin Toolbox for macOS

[English](README.en.md) | **简体中文**

适用于 **联想小新 Pro 13 2019 / 2020（Intel IML 版）**（OpenCore 黑苹果）的 macOS 版 Lenovo Vantage 替代工具，常驻菜单栏。

<p align="center">
  <img src="assets/screenshot.png" alt="XiaoXin Toolbox" width="360" />
</p>

> [!NOTE]
> 本项目由原项目 [pandariayu/thinkbook-toolbox](https://github.com/pandariayu/thinkbook-toolbox) 修改而来，保留原项目链接与核心架构，并针对联想小新 Pro 13 2019 / 2020（Intel IML 版）补充了硬件快捷键事件适配、统一自定义快捷键以及 macOS 15 兼容性修复。

## 相比原项目的新增与改动

- **统一自定义快捷键（设置 → 快捷键）**：支持录入任意单按键、组合键、媒体键以及联想 VPC / WMI 硬件事件，并提供一键**「填充联想硬件键」**，覆盖 8 项常用动作：
  - **切换性能模式（`Fn+Q`）**：在电池节能 / 智能散热 / 极致性能之间轮换
  - **麦克风静音**：切换麦克风静音并显示浮窗提示
  - **触摸板状态提示**：仅显示触摸板启用/禁用浮窗提示（自动读取硬件真实状态）
  - **飞行模式**：同步关闭/恢复 Wi-Fi 与蓝牙并显示浮窗提示
  - **打开系统设置**：快速打开 macOS 系统设置
  - **锁屏**：立即锁定屏幕
  - **屏幕镜像**：直接打开控制中心中的「屏幕镜像」菜单
  - **打开 XiaoXin Toolbox**：展开或收起菜单栏面板（可绑定顶排星号 / Super 键）
- **`XiaoXinVPC.kext` 增强**（参考 [zhen-zen/YogaSMC](https://github.com/zhen-zen/YogaSMC)）：
  - 支持小新 Pro 13（IML）的 `VPC0` `VPCR`/`VPCW` 16 位事件掩码与 `WMIL`（`_UID = "LSK"`）硬件快捷键事件，自动识别父级 EC（`H_EC` / `PNP0C09`）
  - 新增 Compal IT8227E PMC2（`0x6C`/`0x68`）严格只读传感器通道（`v1.5.0+`），支持采集小新 Pro 13（IML）的 CPU/GPU 温度与双风扇精确转速（`FAN1` / `FAN2`，精确到 1 RPM），并结合 `AppleSMC` 作为兜底，同时保留对 ThinkBook 16p Gen 4 MMIO EC 的完整兼容
  - 修复驱动启动时未发布事件计数器导致应用启动后无法监听硬件事件的问题
- **macOS 15 / Xcode 16 兼容与界面修复**：
  - 使用 `#if compiler(>=6.2)` 兼容 Xcode 16 / Swift 6.1 编译，同时在 Xcode 26 / macOS 26 下保留完整 Liquid Glass 效果
  - 修复 macOS 13–15 下菜单栏面板四角出现半透明圆角露边的问题

## 核心功能

- **电池**（在设置中）：养护模式（充到约 60% 停止）、快速充电、USB 常供电，以及电量、健康度、循环次数和温度
- **性能模式与散热监控**：电池节能 / 智能散热 / 极致性能（支持面板切换与 `Fn+Q` 轮换），实时显示 CPU/GPU 温度与双风扇转速（`FAN1` / `FAN2`）
- **键盘与快捷键**：Fn 锁定、键盘背光、自定义快捷键与顶排硬件快捷键捕获
- **快捷键浮窗提示**：切换背光、Fn 锁定、麦克风静音、触摸板、飞行模式或性能模式时，弹出类似 macOS 系统样式的浮窗提示
- **桌面小组件**：显示性能模式、养护模式等状态

## 适用与实测机型

- **联想小新 Pro 13 2019 / 2020（Intel IML 版 / S540-13IML）**
  - 实测环境：i5-10210U，`H_EC` + `VPC0` + `WMIL (LSK)` + Compal IT8227E (`CLEC36WW`)，macOS 15.8.3（性能模式、CPU/GPU 温度、双风扇转速、养护模式、Fn 锁定、键盘背光、`Fn+Q` 与顶排硬件快捷键均已验证通过）

## 安装

1. 从本仓库 [Releases](https://github.com/AiCherub/XiaoXin-toolbox/releases)（或 Actions 构建产物）下载最新的 `XiaoXinToolbox-<版本>.dmg`，或按下方步骤自行编译。
2. **安装 kext：**
   - 把 `OpenCore kext/XiaoXinVPC.kext` 复制到 `EFI/OC/Kexts/`。
   - 在 `config.plist → Kernel → Add` 中添加它（可用 ProperTree 的 *OC Snapshot* 自动添加）。
   - 如果装了 `YogaSMC.kext`，请停用它：两个驱动会竞争同一个联想 `VPC2004` ACPI 设备。
   - 重启。
3. **安装应用：** 把 **XiaoXin Toolbox** 拖到“应用程序”文件夹并打开。应用未经公证，如被 macOS 拦截，请右键点按 → 打开，或执行：
   ```bash
   xattr -dr com.apple.quarantine "/Applications/XiaoXinToolbox.app"
   ```

macOS 账户必须是管理员。

## 权限与使用说明

- **自定义快捷键**：进入菜单栏面板 → 设置（`⌘,`）→ **快捷键**，点击对应动作右侧「录入」即可直接按下键盘按键或笔记本顶排硬件键；也可点击「填充联想硬件键」一键导入小新 Pro 13 对应的 VPC 键位。
- **辅助功能权限**：普通键盘快捷键和硬件键**不需要**辅助功能权限；仅当使用「屏幕镜像」快捷键呼出控制中心菜单时，按提示在「系统设置 → 隐私与安全性 → 辅助功能」中授权即可。
- **蓝牙权限**：首次使用「飞行模式」快捷键切换蓝牙时会请求蓝牙权限。
- **小组件**：在桌面上右键点按 → *编辑小组件…* → 搜索 *XiaoXin*，需保持主应用运行。
- 开启 *截屏键* 后，**F10** 会占用 `⌘⇧S`（“存储为”）。

## 命令行

`tbctl`（在 DMG 的 *Command line* 文件夹或 `dist/tbctl` 中）支持终端控制与调试：

```text
tbctl status
tbctl conservation|rapid|usb|fnlock on|off
tbctl kbd off|low|high|auto
tbctl perf saving|cooling|extreme
tbctl keys                  # 实时监听 VPC / WMI 硬件按键事件
```

## 常见问题

- **“驱动未加载”**：检查 `config.plist` 里的 `XiaoXinVPC.kext` 条目，并确认 `YogaSMC.kext` 已停用。
- **无法捕获 `Fn+Q` 或顶排硬件键**：确认已将本仓库编译的 `XiaoXinVPC.kext` 覆盖到 EFI 并重启，可用 `tbctl keys` 检查是否收到 `VPC bit` 事件。
- **电池信息为空**：添加 `SMCBatteryManager.kext`（VirtualSMC）和 `ECEnabler.kext`。
- **出现异常**：从 `config.plist` 中停用或删除 `XiaoXinVPC.kext` 并重启即可恢复。

## 编译

需要 Xcode 16 或更高版本（支持 macOS 15 与 macOS 26 SDK）：

```bash
bash build.sh       # 构建 dist/XiaoXinVPC.kext、XiaoXinToolbox.app、tbctl
bash make-dmg.sh    # 打包 dist/XiaoXinToolbox-<版本>.dmg
```

更多技术细节见 [docs/details.md](docs/details.md) 与 [docs/vantage-reverse-engineering.md](docs/vantage-reverse-engineering.md)。

## 致谢

- 原项目：[pandariayu/thinkbook-toolbox](https://github.com/pandariayu/thinkbook-toolbox)
- 硬件 VPC / WMI 协议参考：[zhen-zen/YogaSMC](https://github.com/zhen-zen/YogaSMC)

与联想无关。使用风险自负。
