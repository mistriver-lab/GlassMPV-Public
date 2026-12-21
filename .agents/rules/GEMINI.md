---
trigger: always_on
---
# ipa开发 (GlassMPV) - iOS / Swift 6 工程开发守则

本工作区（`ipa开发`，对应 iOS App Target `GlassMPV`、私有主线 `mistriver-lab/GlassMPV` 与公开 CI 镜像 `mistriver-lab/GlassMPV-Public`）专用于纯原生 VideoToolbox ANE 硬件光流播放器与无签 IPA 云端持续交付。

## 1. 工程身份与环境边界
- **目标平台与编译约束**：`iOS 26.0+`、`SWIFT_VERSION: "6.0"`、双核混合架构——系统原生管线（`AVFoundation` / `VideoToolbox` / `CoreMedia` / `CoreVideo` / `SwiftUI` / `Metal`）叠加二期 B 唯一受控外部 SPM 解封装/音频解码底座（`kingslay/FFmpegKit 9.0.2`，严禁引入 `MPVUI` 或其它未经批准的第三方包），工程文件由 `XcodeGen` (`project.yml`) 动态生成，云端构建与模拟器 `XCTest` 在 GitHub Actions (`macos-latest`) 执行。
- **不改核心 Target 标识**：保持 `project.yml` Target `GlassMPV`、Bundle ID `com.glassmpv.player` 与 GitHub 仓库关联不变，确保无缝覆盖安装。

## 2. 硬性防复发门禁（源自 `docs/LESSONS_LEARNED.md`）
0. **初始 Beta 语义版本号铁律**：
   - 使用标准语义化 Beta 版本：`VERSION` 为 `0.1.0-beta.x`，`MARKETING_VERSION` / `CFBundleShortVersionString`（及 `project.yml`）为 `0.1.0`（纯三段数字满足 Apple 规范），`CURRENT_PROJECT_VERSION` / `CFBundleVersion` 随 CI `GITHUB_RUN_NUMBER` 递增，IPA 产物统一命名为 `GlassMPV-<VERSION>-b<BUILD>-unsigned.ipa`。
1. **Swift 6 并发与锁隔离铁律**：
   - 严禁在 `@Sendable` 闭包内直接捕获 `super`；严禁使用 `DispatchQueue.main.sync`。
   - `VTOpticalFlowEngine.swift` 的 `runOpticalFlowTask..#endif` 区间内严禁直接调用 `.lock()` / `.unlock()`，同步操作须封装于独立的同步 helper。
   - 内存采样须使用 `task_self_trap()`（严禁引用全局可变 `mach_task_self_`）及 `MemoryLayout.size(ofValue: sysinfo.machine)`。
2. **XcodeGen 与资源打包铁律**：
   - 严禁在 `project.yml` 的 `targets.GlassMPV` 下添加 `info:` 或 `resources:` 键；保持 `GENERATE_INFOPLIST_FILE: "NO"` 与 `INFOPLIST_FILE: Sources/Info.plist`。
   - `Assets.xcassets` 须保留在 `Sources` 列表内以正确生成 `Assets.car`。
3. **跨 SDK 隔离铁律**：
   - 仅 `iphoneos` 真机 SDK 提供的 `VideoToolbox` 光流 API（`VTLowLatencyFrameInterpolationConfiguration` / `VTFrameRateConversionConfiguration` / `VTFrameProcessor`）必须使用 `#if !targetEnvironment(simulator)` 隔离，确保模拟器 `XCTest` 宿主可编可测。
   - 原帧率硬解直通模式（`runPassthroughTask`）使用跨平台 `AVAssetReader` / `VTDecompressionSession`，在真机与模拟器均可编译运行。
4. **本地与云端双重验证铁律**：
   - 每次提交代码前必须在本地执行 `pytest tests/test_project_integrity.py -v` 并全部通过。
   - 每次代码改动推送后须等待 CI `xcodebuild test`（`GlassMPVTests`）绿灯通过并校验 IPA 产物，且默认自动执行 `gh run download <run_id> -n GlassMPV-unsigned-ipa -D dist` 将最新无签 IPA 下载至本地 `dist/` 目录并向用户输出可点击本地文件路径。

## 5. Token 节流与选模执行规约（任务完成优先）
- **实机日志零截图直读**：严禁使用 `cua-driver` 截屏微信翻看实机日志，统一执行 `python scripts/read_device_log.py`（或 `--list`）直接生成结构化摘要。
- **大文件定位与并发精读**：读取 >600 行 Swift 文件前，先运行 `python scripts/swift_outline.py <file> [--filter <kw>]` 或 `git grep -n` 取精确行号，再并发调用窄区间 `read_file`。
- **单次 CI 收敛监控**：禁止手动高频轮询 `gh run list`/`view --log-failed`，统一执行 `python scripts/ci_watch.py --watch`（单次阻塞监控 + 自动下 IPA + 失败摘要 ≤2.5KB）或 `--summary`。
- **本地门禁先行**：推送前运行 `python scripts/swift_preflight.py` 与 `python -m pytest tests/test_project_integrity.py tests/test_workflow_gates.py -v`（可配置 `git config core.hooksPath .githooks` 启用自动拦截）。
- **选模与网页外脑 Z 轴分流路由（已由 `scripts/model_router.py` 代码化门禁）**：
  - 首轮接单或不确定档位时，直接运行 `python scripts/model_router.py [--files ... | --task ... | --with-log | --prompt "..."]` 获取确定性 Y/Z 轴裁决，禁止凭记忆猜测：
  - **Z 轴外脑分流门禁（Chrome `agy-web-mcp`，禁唤 `Gemini.exe`）**：凡命中 **实机日志联合排查 / ≥3 个代码文件 / 任一目标文件 >1200 行 / 连续 ≥2 轮未解**，首轮先不盲目全量翻读大文件，直接输出 `🌐 [外脑建议]` 并优先使用 `python scripts/pack_gemini_consult.py --topic "<任务>" --desktop [--latest-log] -f <文件...>`（或全局 `pack_for_web --desktop`）打出单包至 `桌面/外脑投递箱/`，外脑直出 `code_patch` 回传后再由本地中低档模型切片轻审落盘；
  - 纯问答 / 查 CI / 下 IPA / 改版本号 / 更新 `STATE.md` 与 `CHANGELOG`：**`Hydrogen (Low)`**，关闭 Orchestrator（免外脑）；
  - ≤2 个纯 SwiftUI 视图文件微调（`Sources/UI/` 或 `GlassMusicSources/UI/` 下非 `Coordinator/Manager/Bridge`）：**`Hydrogen (Medium)`**，关闭 Orchestrator（小文件免外脑）；
  - ≤3 个文件的 Swift 6 修改、并发修复或修补 CI 编译报错：**`Neon (Medium)` 直出**，关闭 Orchestrator；
  - ≥4 个文件跨模块迭代：**Orchestrator + `Neon (Medium/High)`**（优先先走外脑蓝图 + Phase 1 补丁），Plan 必须写死函数签名与 `#if` 边界；
  - 复杂算法 / 死锁 / `-19730` 等底层疑难 / 连续 2 轮未解：先用脚本或外脑（`4 Carbon` 高思考）浓缩证据与方案，本地单轮点射 `Neon (Extra)` 或 `Carbon (Medium)`（严禁 `Carbon (High)` 翻读源码），定案后立即降档；
  - 每个 `beta.x` 发布闭环并写入 `STATE.md` 后再 `/compact` 或换新窗，绝不在任务中途无故打断。
