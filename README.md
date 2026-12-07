# GlassMPV — iOS 26+ 双核 VideoToolbox ANE 光流真补帧 & Metal 超分播放器

> 当前公开测试版本：**`v0.1.0-beta.68`（iOS 26.0+ / Swift 6.0）**  
> 欢迎下载体验并提交 [Bug 反馈](https://github.com/mistriver-lab/GlassMPV-Public/issues/new/choose)！反馈时请尽量附上 App 内一键导出的**黑匣子诊断日志（`.txt`）**。

GlassMPV 是一款专为 Apple Silicon iPhone / iPad（**iOS 26.0+**）打造的轻量级双核播放器：原生管线基于 `AVFoundation` / `VideoToolbox` / `Metal` 实现 **ANE 硬件光流真补帧**、**Metal 3-Pass Anime4K 超分**与 **BT.2020 P010 真 EDR** 渲染；非原生封装（MKV / AVI / FLV / TS / DTS-HD / TrueHD / PGS 图形字幕等）由受控集成的 `FFmpegKit 9.0.2` 无缝接管解封装与 VideoToolbox 硬解，搭配 **Liquid Glass** 液态玻璃交互界面。

---

## 核心特性

1. **ANE 硬件光流真补帧（`VTFrameProcessor`）**
   - 优先调用 `VTLowLatencyFrameInterpolationConfiguration` 低内存 `420v` 管线，辅以 `VTFrameRateConversionConfiguration` 兜底，支持 **2× / 60fps / 96fps / 120fps** 四档目标帧率与 ProMotion 物理档位锁频（48Hz / 60Hz / 120Hz）。
   - 支持 **2× 空间硬件超分（`spatial2x`）** 与 **iPad 大屏 2K ANE 档位**（短边 `>=1480` 且长边 `>=2200` 的 iPad 在 2× 模式解锁 `2304×1296`），内置算力预算自适应与 `ThermalState` 温控降/升档保护。
   - 不支持 `spatial2x` 的机型会在首帧自动熔断回退至标准 ANE 光流，避免重复错误。

2. **双核混合解码与原画直通**
   - **原生优先**：MP4 / HLS 走低功耗 `AVAssetReader` / `VTDecompressionSession` 硬解链路。
   - **FFmpegKit 9.0.2 接管非原生容器**：自动处理 MKV / AVI / WebM / TrueHD / DTS-HD / FLAC 多音轨与内封 ASS/SRT/PGS 图形字幕，并优先启用 `AV_HWDEVICE_TYPE_VIDEOTOOLBOX` 硬解。
   - **原帧率直通模式**：关闭补帧时直接硬解送显，功耗最低。

3. **纯 Metal 多 Pass 画质增强与 BT.2020 真 EDR**
   - 自研 3-Pass 半精度 **Anime4K** Compute Kernel（`Full` / `Fast` / `Lite` 异构调度）与 `MTLFXSpatialScaler` 低清超分，支持点击「分屏对比 / 原画对比」且暂停态即时刷新。
   - 原生 `.rgba16Float` 渲染管线保留 BT.2020 10-bit P010 HDR/EDR 动态范围与杜比视界原厂映射。

4. **多端片源、字幕与系统集成**
   - 支持本地文件、系统相册、夸克网盘（原画直链代理 + Keychain 安全存储）、Emby、WebDAV / Alist 及 `NWBrowser` Bonjour 局域网自动发现。
   - 支持 PGS 图形字幕、8 种文本编码即时切换与繁转简（`Hant-Hans`），以及锁屏/耳机线控（`MPNowPlayingInfoCenter`）、后台音频与画中画（PiP）前后台平滑恢复。

5. **飞行黑匣子诊断与防闪退护栏**
   - 内置 `CrashBlackboxRecorder` 面包屑记录、POSIX 信号/Jetsam 异常强杀识别、实时内存水位响应，以及一键导出 `.txt` 诊断日志入口。

---

## 下载与安装（无签名 IPA）

1. 前往 [**Releases 页面**](https://github.com/mistriver-lab/GlassMPV-Public/releases) 下载最新 **`GlassMPV-<VERSION>-b<BUILD>-unsigned.ipa`**（无需登录 GitHub 即可下载；也可在 Actions 构建记录中获取 `GlassMPV-unsigned-ipa` 产物）。
2. 使用 **TrollStore（巨魔）**、**SideStore**、**AltStore** 或 **Sideloadly** 签名安装至 **iOS 26.0+** 设备。

> **本地源码构建**：本工程由 [project.yml](project.yml) 配合 `XcodeGen` 动态生成 Xcode 工程，云端使用 `Xcode 26.6`（`iOS 26.5 SDK`）构建并通过 `GlassMPVTests`（127 项单元测试）。

---

## 反馈 Bug 指南

遇到播放异常、闪退、音画不同步、字幕显示或补帧/超分问题，请：
1. 在 App 内打开「**设置 / 诊断中心**」导出**黑匣子诊断日志（`.txt`）**；
2. 点击 [**提交 Bug 反馈**](https://github.com/mistriver-lab/GlassMPV-Public/issues/new?template=bug_report.yml)，按模板填写机型、iOS 版本、片源格式并附上 `.txt` 日志。

---

## 目录结构

- `Sources/Engine/`：ANE 光流引擎（`VTOpticalFlowEngine.swift` / `RemoteStreamOpticalFlowWorker.swift`）、`FFmpegKit` 解复用解码（`FFmpegDemuxDecodeSession*.swift`）、Metal 增强（`MetalVideoEnhancer*.swift`）、本地代理与黑匣子记录
- `Sources/Metal/`：预编译 `.metal` 着色器（`Anime4KSuperRes.metal` 等，`MTL_FAST_MATH=NO`）
- `Sources/Models/`：光流配置、字幕模型、遥测与版本元数据
- `Sources/UI/`：Liquid Glass 播放界面、片源库、字幕与诊断面板
- `tests/`：`GlassMPVTests` Swift XCTest 套件与 Python 工程完整性门禁测试
- `.github/workflows/build-ios.yml`：GitHub Actions `macos-latest` 自动单测与无签 `.ipa` 打包流水线

---

## 开源协议

本项目基于 **[GNU General Public License v3.0 (GPL-3.0)](LICENSE)** 协议开源（与所集成的 `kingslay/FFmpegKit` 保持许可证兼容）。
