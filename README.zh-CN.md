# Velo

一款使用 Swift 6 与无锁事件管线构建的高性能原生 macOS 窗口管理器。

[![CI](https://github.com/rispika/Velo/actions/workflows/ci.yml/badge.svg)](https://github.com/rispika/Velo/actions/workflows/ci.yml)
[![平台](https://img.shields.io/badge/platform-macOS%2014%2B-black?logo=apple)](https://github.com/rispika/Velo)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift)](https://github.com/rispika/Velo)
[![许可证](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

简体中文 | [English](README.md)

---

## 概述

Velo 在同一个原生 macOS 进程内提供分屏、TrackFlow 手势、程序坞预览、Cmd-Tab Plus 和调度中心增强。各模块共享窗口索引、无锁事件通道和 8 MiB 缩略图缓存。辅助功能请求在事件线程之外执行，超时为 150 毫秒。

运行 `swift test -c release` 可复测 10 万次事件的策略读取、路由和统计，平均耗时目标低于 5 微秒，不含辅助功能调用和渲染时间。调度中心空闲检测由每秒 4 次降至每 2 秒 1 次，指针移动可提前唤醒。

## 功能特性

### 会议防社死模式

用 **⌃⌥⇧P** 或菜单栏开关启用。在「分屏与悬浮岛」中增删隐私应用 Bundle ID 和不区分大小写的标题关键词。Velo 会尝试收纳当前可见的隐私窗口，遮挡预览和标题，并默认在 Command-Tab Plus 中后置隐私应用。按住 **Option** 可查看收纳条，退出时自动恢复本次收纳的窗口。

自动感应默认关闭。开启后每两秒检查会议应用和默认输入设备占用情况。手动开启后需手动关闭。静音会议可能漏判，其他录音也可能触发。共享前请检查桌面，尤其是新开、全屏、已排除或限制移动的窗口。Velo 无法遮挡其他应用内部及边缘露出部分的内容。

启用边缘收纳后，通过预览卡右键菜单或菜单栏整组收纳。用 **⌃⌥⇧⌘←/→** 整组跨屏，也可用快捷环的跨屏扇区，按住 Shift 移至上一屏。把 Dock 或 Command-Tab 窗口卡拖到边缘或角落可与相邻窗口分屏成组，拖到中央最大化。

演示画幅以屏幕点为单位，按 16:9 居中并等比缩小以适配小屏。仅打开可信链接，支持 `velo://safe/on`、`velo://safe/off`、`velo://safe/toggle`、`velo://present/1080p`、`velo://present/720p`、`velo://present/900p`。

### 窗口吸附与布局

- **54 种平铺布局**——半屏、三分、四分、六分、八分以及 3×3 九宫格，全部由统一的缝隙宽度模型解析（`SnapLayout.swift`）。
- **拖拽至边缘/角落吸附**，附实时预览浮层，以及基于**空位智能建议**的吸附——将拖拽窗口直接落入最近的空闲格位。
- **Snap Island 悬浮岛**——拖到顶部中央松手即可最大化，也可从 12 个区域选择最大化、半屏、三分屏或四分屏。四角优先于空槽。
- **Aero Shake 晃动隐藏**——晃动窗口即可隐藏其他应用（保留当前应用窗口）；再次晃动恢复。
- **撤销与还原**——每窗口吸附前帧历史记录、Hide-All 层叠顺序还原栈，以及最大化后一秒内按 Esc 撤销。
- **连续执行**——重复按下同一快捷键可在相关布局间循环切换（如半屏 → 三分之二 → 三分之一）。

### TrackFlow 与分割条

- **TrackFlow**——在窗口标题栏上使用触控板方向手势，在抬起手指前即可切换平铺窗口；约 1.5 秒驻留确认所选操作，向下滑动最小化，张开切换原生全屏，捏合选中关闭窗口，继续捏合选中退出应用，张开回退，抬手确认。可设为按住 Option 才触发。
- **Split Divider 分割条**——光标悬停在平铺接缝上时出现半透明拖拽手柄；拖拽可实时调整 2 路与 4 路中心分隔线两侧的所有相邻窗口，双击即可交换窗口对。

### Dock 增强

- **Dock 预览**——悬停 Dock 图标即可查看带实时 `ScreenCaptureKit` 缩略图的毛玻璃窗口卡片，支持卡片关闭按钮、点击聚焦与滚轮最小化。
- **Dock Lock 防漂移**——在多显示器环境下锁定 Dock 位置，需满足前置条件（Dock 在底部、关闭自动隐藏、启用独立桌面）。
- **Flick Dock 快捷操作**——类 Windows 任务栏式点击切换：点击 Dock 应用图标显示/激活，再次点击最小化其可见窗口，再次点击恢复。

### Cmd-Tab Plus 与调度中心增强

- **Cmd-Tab Plus**——MRU 应用切换器，附带各应用的实时窗口卡片与缩略图，完全由 tap 线程意图驱动。
- **调度中心增强**——检测调度中心 / App Exposé 场景，为悬停窗口提供关闭按钮与快捷键退出应用能力，无需离开场景即可操作。

### 原生偏好设置与实时诊断

- 原生 SwiftUI 设置窗口，包含八个分区：通用、布局与快捷键、分屏与悬浮岛、TrackFlow、Dock 增强、Cmd-Tab 与调度中心、排除应用、性能与诊断。
- 自定义全局快捷键录制器（含冲突检测）、全局或按模块排除应用（TrackFlow、分屏、Cmd-Tab Plus、程序坞），以及一键 JSON 配置导入/导出。
- 本地实时诊断：tap 回调延迟直方图、tap 禁用计数、缩略图缓存命中/未命中率与 RSS 内存采样（仅本机展示，不上传）。

## 平铺组、情景工作区与径向快捷环

- 用 Velo 将窗口相邻平铺。点击 Dock 预览中的分组卡片，或在 Cmd-Tab Plus 确认窗口，即可整组恢复并前置。右键可整组最小化、解除分组，或在同一批窗口重新平铺后恢复上次分隔条比例。拖离的窗口会退出分组。
- 在「分屏与悬浮岛 → 情景工作区」为各显示器组合分别选择本地快照，指定悬浮岛预设。可按 Bundle ID 聚焦或隐藏运行中的应用。通过菜单栏、配置「切换到下一工作区」快捷键或执行 `open 'velo://workspace/Deep%20Work'` 切换。只打开可信链接。
- 填写专注模式标识（如 `com.apple.focus.work` 或后缀 `Work`）后，每五秒读取一次本机状态。此功能依赖未公开的 macOS Assertions.json 格式。权限不足或格式变化时仍可手动切换。自定义专注模式的标识可能不同于显示名称。
- 径向快捷环默认关闭。选好功能键，在目标窗口上按住，指向布局后松开，回到中心取消。左上最大化，右上移至下一显示器，左下和右下分别平铺到两侧三分之一区域。部分键盘需同时按 Fn。
- 开启 Dock 预览并授予录屏权限后，快速靠近 Dock 时可提前在原有 8 MiB 缓存中预热一个可见窗口。诊断面板显示预热命中和完成捕获次数。

## 高级操作与自动化

在「分屏与悬浮岛」中开启任意位置拖动。默认按住 ⌃⌥ 移动，按住 ⌃⌥⇧ 从最近的边角缩放，可更换组合键、限制后台窗口操作，并选择标准、超宽屏或全部布局。在快捷键设置中可为 70/30、30/70 和 25/50/25 居中平铺分配按键。

同一页面支持命名、保存、恢复和删除显示器快照。菜单栏可快速保存以时间命名的快照。可见窗口标题和位置仅保存在本机，不随配置导出。按显示器 UUID 集合匹配拓扑，再按窗口标识或应用与标题匹配窗口。启用自动恢复后，显示器变化或唤醒稳定 1.3 秒后恢复最近匹配的快照。

开启边缘收纳后，用 ⌃⌘⇧ 加 ←、→、↓ 将窗口移至外缘。点击 24 点露出条或按 ⌃⌘⇧↑ 呼出，收纳列表清空后再次按键可收回上一个窗口。退出、关闭功能或显示器变化时会尝试还原。部分应用可能拒绝辅助功能操作。

切换器可改用 ⌥Tab 或扁平全窗口列表。输入字母搜索，退格删除，← → 切换，↑ ↓ 翻页。按住触发键时额外按 ⌃W、⌃Q、⌃H 分别关闭窗口、退出或隐藏应用。虚拟机和远程桌面默认透传。

安装 Velo 后可通过以下命令异步触发操作，参数区分大小写。仅打开可信链接，链接可移动窗口或在本机保存快照。

```sh
open -g 'velo://layout/left70'
open -g 'velo://tile/wide'
open -g 'velo://snapshot/save'
open -g 'velo://snapshot/restore'
open -g 'velo://stash/left'
Packaging/velo stash peek
Packaging/velo safe toggle
Packaging/velo present 1080p
Packaging/velo tile right70
Packaging/velo layout centerHalf
```

布局名称见 SnapLayout.swift 的 LayoutID。平铺支持 twoColumns、threeColumns、quadGrid、masterAndStack、wide、left70 和 right70。收纳支持 left、right、bottom 和 peek。

## 系统要求

- macOS 14.0（Sonoma）或更高版本
- Xcode 16 或更高版本（Swift 6 工具链）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

## 构建与安装

```sh
git clone https://github.com/rispika/Velo.git
cd Velo

make generate   # 根据 project.yml 生成 .build/Velo.xcodeproj
swift test      # 运行核心单元测试
make test       # 运行 VeloCoreTests（Release 无宿主单元测试 + 微基准）
make build      # 构建 Release 版 Velo.app 至 .build/DerivedData
make install    # 构建 Release 并暂存安装到 /Applications/Velo.app（失败自动回滚）
make clean      # 清理 .build/ 构建目录
```

如需在 Xcode 中直接开发，可执行 `xcodegen generate && open Velo.xcodeproj`（生成的 `.xcodeproj` 已由 `.gitignore` 忽略，`project.yml` 为唯一工程配置源）。

## 权限与隐私

| 权限 | 用途说明 |
|---|---|
| **辅助功能** | 窗口移动与几何查询、全局快捷键以及手势/事件路由。 |
| **屏幕录制**（可选） | 为 Dock 预览与 Cmd-Tab Plus 提供实时缩略图。未授权时自动回退为标准应用图标。 |

Velo 完全在本地运行，不发起任何网络请求、不收集分析数据、不传输任何信息。

## 架构与项目结构

```
.
├── project.yml             # XcodeGen 工程规格文件（唯一工程配置源）
├── Info.plist              # 应用元信息与权限说明
├── Makefile                # 生成、构建、测试、安装与清理工作流
├── Resources/
│   └── AppIcon.icns        # 原生 macOS 应用图标
├── Sources/
│   ├── VeloAtomics/        # C11 无锁 SPSC 环形缓冲区与原子操作（仅头文件）
│   ├── VeloCore/           # 纯 Swift 6 核心：几何、布局、状态机、规划器
│   │   ├── Concurrency/    #   SPSCRing
│   │   ├── Config/         #   SettingsStore、Telemetry
│   │   ├── Events/         #   InputContracts（tap 事件归约器）
│   │   ├── Geometry/       #   ScreenGeometry、SnapLayout
│   │   ├── Modules/        #   TrackFlowFSM、AeroShakeDetector、DockLockPolicy
│   │   └── Windowing/      #   TilingEngine、WindowHistory
│   └── VeloApp/            # AppKit 应用目标（LSUIElement 后台代理）
│       ├── Adapters/       #   EventHub、AXExecutor、ThumbnailCache、WindowIndex 等
│       ├── App/            #   AppCoordinator、WindowEngine
│       ├── Modules/        #   Snapping、TrackFlow、Dock、CommandTab、MissionControl
│       ├── Overlay/        #   浮层面板
│       └── UI/             #   设置、菜单栏、引导页、快捷键录制器
└── Tests/
    └── VeloCoreTests/      # 无宿主单元测试 + 热路径微基准测试
```

完整技术架构、并发模型与核心契约请参阅 [`ARCHITECTURE.md`](ARCHITECTURE.md)。

## 贡献与许可证

欢迎贡献代码——请先阅读 [`CONTRIBUTING.md`](CONTRIBUTING.md)。安全问题请按照 [`SECURITY.md`](SECURITY.md) 私下报告。版本规则与校验步骤见[版本规范](VERSIONING.md)。版本历史见 [`CHANGELOG.md`](CHANGELOG.md)。

Velo 基于 [MIT 许可证](LICENSE) 开源发布。

## 分屏操作与发布

菜单和快捷键设置提供四分列、四分之三宽、六分区、九宫格、主窗与侧叠以及每次 10 点的移动和缩放。新增操作默认不绑定快捷键。拖动分割线后，可对各窗口使用“恢复”。隐藏菜单栏图标后，重新打开 Velo.app 即可进入设置。

运行 `Packaging/package.sh` 可生成双架构 DMG、SHA-256 校验和及 Homebrew Cask。未配置证书时采用临时签名，系统可能阻止打开。签名、公证和标签发布方式见[发布说明](README.md#packaging-and-releases)。
