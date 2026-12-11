# XiaoXin Toolbox for macOS

[English](README.en.md) | **简体中文**

适用于 **联想小新 Pro 13 2019 / 2020（Intel IML 版）**（OpenCore 黑苹果）的 macOS 版 Lenovo Vantage 替代工具，常驻菜单栏。

<p align="center">
  <img src="assets/screenshot.png" alt="XiaoXin Toolbox" width="360" />
</p>

> [!NOTE]
> 本项目由 [pandariayu/thinkbook-toolbox](https://github.com/pandariayu/thinkbook-toolbox) 修改而来。

## 相比原项目的新增与改动

- **自定义菜单栏状态栏监控（设置 → 状态栏）**：
  - 支持在菜单栏图标右侧自由组合显示实时监控指标（首次启动默认显示电量），共 **13 项**可选：电量、电池电压、电池电流、CPU / GPU / 主板温度、CPU 占用率、RAM 占用率、风扇 1 / 风扇 2 转速、网络上传 / 下载速率、性能模式状态
- **主面板实时监控与 5 分钟趋势折线图**：
  - 性能卡片下方新增 **温度**（主板 / CPU / GPU）、**风扇**（风扇 1 / 风扇 2）、**电池**（电压 / 电流）与 **网络** 四项状态
  - 点击任意监控行即可平滑展开/收起近 **5 分钟**趋势折线图
- **统一自定义快捷键与系统动作增强（设置 → 快捷键）**：
  - 支持录入任意单按键、组合键、媒体键以及联想 VPC / WMI 硬件事件，覆盖 9 项常用动作：
    - **切换性能模式**：在电池节能 / 智能散热 / 极致性能之间轮换
    - **麦克风静音**：注入型内置麦克风的 CoreAudio `HogMode` 独占静音，确保运行中的会议/语音软件也能真正静音，取消静音或退出应用时自动释放恢复
    - **刷新**：向前台应用发送 Command + R，等同于按下 `⌘R`
    - **触摸板状态提示**：通过 `VPCR(0x1B)` 直接读取硬件真实开关状态并显示启用/禁用浮窗
    - **飞行模式**：同步关闭/恢复 Wi-Fi 与蓝牙并显示浮窗提示
    - **打开系统设置**：快速打开 macOS 系统设置
    - **锁屏**：立即锁定屏幕
    - **屏幕镜像**：展开控制中心中「屏幕镜像」子菜单
    - **打开 XiaoXin Toolbox**：展开或收起菜单栏面板
- **三级键盘背光浮窗追踪**：
  - 追踪硬件 `Fn+Space` 3 级背光（关 / 低 / 高）并显示浮窗提示
- **全面更名为 XiaoXin（`v3.0.0`）与 macOS 15 / Xcode 16 兼容优化**：
  - 应用包、桌面小组件（`XiaoXinWidget`）、驱动（`XiaoXinVPC.kext`）、命令行与 DMG 全面更名，应用内自动更新指向本仓库 Releases
  - 与上游项目 [thinkbook-toolbox](https://github.com/pandariayu/thinkbook-toolbox) 独立分支，专为联想小新 Pro 13 2019 / 2020（Intel IML 版）做优化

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

- **自定义状态栏**：进入菜单栏面板 → 设置（`⌘,`）→ **状态栏**，拖拽（或双击 / 右键）即可增删状态栏图标右侧显示的监控指标并调整顺序。
- **自定义快捷键**：进入菜单栏面板 → 设置（`⌘,`）→ **快捷键**，点击对应动作右侧「录入」即可直接按下键盘按键或笔记本顶排硬件键；也可点击**「填充小新默认快捷键」**一键导入小新 Pro 13 默认键位。
- **辅助功能权限**：普通键盘快捷键和硬件键**不需要**辅助功能权限；仅当使用「屏幕镜像」快捷键呼出控制中心菜单，或使用「刷新」快捷键发送 Command + R 时，按提示在「系统设置 → 隐私与安全性 → 辅助功能」中授权即可。
- **蓝牙权限**：首次使用「飞行模式」快捷键切换蓝牙时会请求蓝牙权限。
- **系统音频录制权限**：开启「杜比音效」需要 macOS 14.2+，首次开启时会请求「系统音频录制」权限（仅实时处理音频流，不录制、不保存）。
- **桌面小组件**：在桌面上右键点按 → *编辑小组件…* → 搜索 *XiaoXin*，需保持主应用运行（macOS 14+）。

## 命令行

`tbctl`（在 DMG 的 *Command line* 文件夹或 `dist/tbctl` 中）支持终端控制与调试：

```text
tbctl status                # 查看性能模式、温度/双风扇、触摸板、EC 电池详情及驱动后端
tbctl conservation|rapid|usb|fnlock on|off
tbctl kbd off|low|high|auto
tbctl perf saving|cooling|extreme
tbctl keys                  # 实时监听 VPC / WMI 硬件按键事件
tbctl ec [watch [seconds]]  # 查看 EC RAM 快照（watch 模式高亮变化字节）
```

## 常见问题

- **“驱动未加载”**：检查 `config.plist` 里的 `XiaoXinVPC.kext` 条目，并确认 `YogaSMC.kext` 已停用。
- **无法捕获 `Fn+Q` / 顶排硬件键，或缺少主板/电池 EC 传感器**：确认已将本仓库最新的 `XiaoXinVPC.kext`（`v1.6.0`）覆盖到 EFI 并重启，可用 `tbctl status` 和 `tbctl keys` 检查驱动状态与 `VPC bit` 事件。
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
