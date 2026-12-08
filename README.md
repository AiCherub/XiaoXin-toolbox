<img width="1280" height="640" alt="GitHub Banner" src="https://github.com/user-attachments/assets/b8595e29-9921-4037-88ff-38b5be363a10" />

# ThinkBook Toolbox for macOS

[English](README.en.md) | **简体中文**

适用于 **ThinkBook 16p G4 IRH (21J8)** 的 MacOS版 Lenovo Vantage 替代品

> [!important]
> 如果你也有ThinkBook 16p的其它版本（如G5 2025款），欢迎随时在此贡献您的扬声器和麦克风驱动适配，为广大thinkbook用户出一份力

> [!CAUTION]
> **正在使用 NullMoth（1401）NVIDIA 驱动？** 截至 2026 年 12 月，国内黑苹果社区有用户反馈该驱动
> 可能导致部分 RTX 30–50 系列显卡损坏，初步怀疑与 GPU 固件（GSP）接管电源管理有关。此问题
> **尚未证实**，但在解决之前，请自行承担使用风险，避免在 macOS 中进行高负载的显卡任务，并留意
> 本工具「性能模式」中显示的 GPU 温度。ThinkBook Toolbox 本身不会安装、也不需要该驱动。

## 功能

- **电池**（在设置中）：养护模式（充到约 80% 停止）、快速充电、USB 常供电，以及电量、健康度、循环次数和温度
- **性能模式：** 电池节能 / 智能散热 / 极致性能，并显示 CPU 和 GPU 温度及两个风扇的转速
- **声音：** 扬声器调校，还原联想为本机做的杜比扬声器设置，有电影、音乐、游戏、人声模式，能识别人声或音乐并自动调整的动态模式，以及动态和电影模式下更宽的声场
- **键盘：** Fn 锁定、键盘背光、F1/F4 静音键及指示灯、F10 / PrtSc 截屏键
- **快捷键提示：** 按 Fn+空格（背光）、Fn+Esc（Fn 锁定）、F4（麦克风）或切换性能模式时，弹出类似 macOS 音量提示的液态玻璃浮窗
- **液态玻璃面板：** 支持深色、浅色或跟随系统
- **桌面小组件：** 显示性能模式、温度、风扇和扬声器调校
- **驱动：** 检查并安装[扬声器（仅适用于G4）](https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Speakers)和[麦克风（仅适用于G4）](https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Microphone)驱动

## 安装

1. 从 [Releases](https://github.com/pandariayu/thinkbook-toolbox/releases) 下载最新的
   `ThinkBookToolbox-<版本>.dmg`。
2. **kext：**
   - 把 `OpenCore kext/ThinkBookVPC.kext` 复制到 `EFI/OC/Kexts/`。
   - 在 `config.plist → Kernel → Add` 中添加它（可以用 ProperTree 的 *OC Snapshot* 自动添加）。
   - 如果装了 YogaSMC，请停用它：两个驱动使用同一个联想 ACPI 设备。
   - 重启。
3. **应用：** 把 **ThinkBook Toolbox** 拖到“应用程序”文件夹并打开。应用未经公证，如果被 macOS
   拦截，请右键点按 → 打开。
4. **可选，让 F4 麦克风静音键可用：** 把 `SSDT-PS2K-MicMute.aml` 复制到 `EFI/OC/ACPI/`，并在
   `ACPI → Add` 中添加。

macOS 账户必须是管理员。DMG 里的 *READ ME FIRST.txt* 也有同样的步骤。

## 说明

- **扬声器调校** 需要 macOS 14.2 或更高版本，首次使用会请求一次“系统音频录制”权限。
  音频只做实时处理，不会被录制。仅在内建扬声器上可用。**动态**模式会用 Apple 内置的本地声音分类器
  判断正在播放的是人声还是音乐，并相应调整人声增强、音量均衡和均衡器，效果类似 Windows 上杜比的动态模式。
- **小组件：** 在桌面上右键点按 → *编辑小组件…* → 搜索 *ThinkBook*。需要保持应用运行。
- 开启 *截屏键* 后，**F10** 会占用 ⌘⇧S（“存储为”）。

## 命令行

`tbctl`（在 DMG 的 *Command line* 文件夹里）可以在终端里做同样的操作：

```text
tbctl status
tbctl conservation|rapid|usb|fnlock on|off
tbctl kbd off|low|high|auto
tbctl perf saving|cooling|extreme
tbctl ec [watch]          # 温度和风扇
tbctl drivers             # 扬声器 / 麦克风驱动状态
```

## 常见问题

- **“驱动未加载”：** 检查 `config.plist` 里的 kext 条目，并确认 YogaSMC 已停用。
- **没有温度或风扇读数：** 需要 EFI 中的 ThinkBookVPC 为 1.2.0 或更高版本。
- **电池信息为空：** 添加 `SMCBatteryManager.kext`（VirtualSMC）和 ECEnabler。
- **出现异常：** 从 `config.plist` 中删除 kext 条目并重启。

## 编译

需要 Xcode 16 或更高版本。

```bash
bash build.sh       # dist/ThinkBookVPC.kext、ThinkBookToolbox.app、tbctl
bash make-dmg.sh    # dist/ThinkBookToolbox-<版本>.dmg
```

与联想无关。使用风险自负。


<a href="https://www.star-history.com/#pandariayu/thinkbook-toolbox&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date" />
  </picture>
</a>
