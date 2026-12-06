# Velo

一款使用 Swift 6 与无锁事件管线构建的高性能原生 macOS 窗口管理器。

[![CI](https://github.com/rispika/Velo/actions/workflows/ci.yml/badge.svg)](https://github.com/rispika/Velo/actions/workflows/ci.yml)
[![平台](https://img.shields.io/badge/platform-macOS%2014%2B-black?logo=apple)](https://github.com/rispika/Velo)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift)](https://github.com/rispika/Velo)
[![许可证](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

简体中文 | [English](README.md)

---

## 概述

Velo 是一款将输入延迟与内存占用视为首要工程约束的原生 macOS 窗口管理器。窗口吸附、手势与切换功能由运行在独立 `CFRunLoop` 上的专用 `CGEventTap` 驱动，通过 C11 原子操作实现的无锁单生产者/单消费者环形缓冲区（`VeloAtomics`）将事件移交主线程。所有几何计算统一使用 Quartz 全局坐标系；辅助功能 IPC 在 tap 线程之外批量执行，消息超时 0.15 秒，并针对 Chromium/Electron 应用做了加速处理；GPU 窗口缩略图由预算为 8 MiB 的 `ScreenCaptureKit` 缓存提供。最终呈现出一个在高负载下依然流畅、空闲时几乎零后台开销的窗口管理器。

## 功能特性

### 窗口吸附与布局

- **54 种平铺布局**——半屏、三分、四分、六分、八分以及 3×3 九宫格，全部由统一的缝隙宽度模型解析（`SnapLayout.swift`）。
- **拖拽至边缘/角落吸附**，附实时预览浮层，以及基于**空位智能建议**的吸附——将拖拽窗口直接落入最近的空闲格位。
- **Snap Island 悬浮岛**——拖动至屏幕顶部呼出的无文字图标胶囊，提供三组微型屏幕布局（共 8 个区域）：左右半屏、四宫格与上下半屏。
- **Aero Shake 晃动隐藏**——晃动窗口即可隐藏其他应用（保留当前应用窗口）；再次晃动恢复。
- **撤销与还原**——每窗口吸附前帧历史记录、Hide-All 层叠顺序还原栈，以及最大化后一秒内按 Esc 撤销。
- **连续执行**——重复按下同一快捷键可在相关布局间循环切换（如半屏 → 三分之二 → 三分之一）。

### TrackFlow 与分割条

- **TrackFlow**——在窗口标题栏上使用触控板方向手势，在抬起手指前即可切换平铺窗口；约 1.5 秒驻留确认所选操作，向下滑动最小化，张开放大，捏合分阶段执行关闭再退出应用，且可通过反向张开安全回退。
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
- 自定义全局快捷键录制器（含冲突检测）、按应用排除列表，以及一键 JSON 配置导入/导出。
- 本地实时诊断：tap 回调延迟直方图、tap 禁用计数、缩略图缓存命中/未命中率与 RSS 内存采样（仅本机展示，不上传）。

## 系统要求

- macOS 14.0（Sonoma）或更高版本
- Xcode 16 或更高版本（Swift 6 工具链）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

## 构建与安装

```sh
git clone https://github.com/rispika/Velo.git
cd Velo

make generate   # 根据 project.yml 生成 .build/Velo.xcodeproj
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

欢迎贡献代码——请先阅读 [`CONTRIBUTING.md`](CONTRIBUTING.md)。安全问题请按照 [`SECURITY.md`](SECURITY.md) 私下报告。版本历史见 [`CHANGELOG.md`](CHANGELOG.md)。

Velo 基于 [MIT 许可证](LICENSE) 开源发布。
