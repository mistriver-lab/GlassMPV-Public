# 🧭 项目状态与会话交接中枢 (STATE.md)
> 🚨 **反重力智能体铁律**：每次开启新会话首轮静默读取本文件，并在回复开头输出 <50 字【现场复原快照】。

## 📌 项目基本元数据
- **工程名称**：`ipa开发`（私有主线 `mistriver-lab/GlassMPV` @ `c26c841` / 公开 CI 镜像 `mistriver-lab/GlassMPV-Public` @ `c26c841` | 最新交付 IPA `dist/GlassMPV-0.1.0-beta.19-b64-unsigned.ipa`）
- **当前阶段**：`已完成 v0.1.0-beta.19 (Build 64)：加固 HDR10 PQ fast-math 防 NaN 花屏、极限离群光流过滤与 4 槽 splatSlots 防并发覆写；扩深远端前向缓冲至 30s + 4 路前瞻预取 + 8s 快速重试 + 2MB 代理背压与首块挂接去竞态解决播放期时不时缓冲；新增 GPU 异常/切镜与 AVPlayer 缓冲等待诊断黑匣子；CI Run 46594611373 全绿 62/62（10m58s）`
- **最后活跃时间**：`2026-12-01 15:10:00` | **最近安全快照**：`c26c841`（CI Run `46594611373` 绿灯出包）
- **运行环境**：`Swift 6.0 / iOS 26+ / XcodeGen + GitHub Actions macOS CI (无本地 Xcode)`

---

## 🎯 当前核心推进焦点 (Active Focus)
`已完成 v0.1.0-beta.19 (Build 64)：夸克在线 4K HDR10 GPU 补帧防花屏加固 + 30s 深缓冲/4路预取防播放卡顿 + 花屏/缓冲运行期诊断监控；CI Run 46594611373 全绿 62/62`
- 最近交付闭环（更早的历史里程碑已归档至 [CHANGELOG.md](CHANGELOG.md)）：
    - **4K HDR10 防花屏 + 30s 防缓冲 + 运行期黑匣子诊断 (`v0.1.0-beta.19`)**：针对 `GlassMPV-Log-20261201-142751.txt`（4K HDR10 PQ 夸克在线片源及 `2666.5s` 处 2 秒缓冲冻结），修复 `toneMapPQToSDR709H` 负幂 `pow(0)` 在 fast-math 下的 NaN 荧光色块隐患及 `yuvSampleToRGBH` 非有限值钳位，在 `splatFlowToMidpoint` 剔除极端离群矢量（`fbErr > 0.08 && mag > 0.12`）并将 `splatSlots` 扩至 4 槽防止 CPU/GPU 并发覆写；将 `AVPlayerItem.preferredForwardBufferDuration` 扩深至 `30s`、`LocalHTTPStreamProxy` 前瞻预取升至 `4` 路、请求超时缩至 `8s` 快速重试、直传背压放宽至 `2MB` 并修复 `launchFetchTask` `initialSubscribers` 首块挂接竞态；同时在 `MetalPyramidOpticalFlow` 与 `VTOpticalFlowEngine` 中增加零开销 GPU `outlierFlowRatio` / `nonFiniteFlowCount` 与 `[remote][flow-anom]` / `[remote][stall]` KVO 监控及 `diag(cut=,anom=,stall=)` 实时诊断尾标。
    - **4K 2× 零降采样光流 + 真流式代理 + Seek 双重重置消除 (`v0.1.0-beta.18`)**：在 `RemoteOpticalFlowBudgetPlanner.shouldUseHybridFlowWarp` 中将 `>1920px` 的 `2×` 档位全线切换至零降采样原生 GPU 光流；将 `LocalHTTPStreamProxy` 重构为 `ChunkStreamSubscriber` + `streamChunk` 1MB 边下边传流式分块模型；为 `RemoteClockContinuityGuard` 增加 `postSeekKeyframeGraceUntilPTS` 1.5s 关键帧回退容忍窗口。
    - **中点光流泼溅消虚影 + 748MB 内存封顶 + 4K HDR10 与自动降级修复 (`v0.1.0-beta.17`)**：引入 3-Pass 中点 Z-Order 前向泼溅与方向性可见性 `(vis0, vis1)` 消除高刷边缘虚影；封顶 `1440×810` 画布、加密 `CVMetalTextureCacheFlush`、`load()` 保留自动降级回调并解锁 `8-bit 420v/420f` HDR10 补帧与 PQ 色调映射。

---

## 📚 领域规约与防复发门禁
- 工程专属铁律：[.agents/rules/GEMINI.md](.agents/rules/GEMINI.md)
- 历史踩坑与防复发沉淀：[docs/LESSONS_LEARNED.md](docs/LESSONS_LEARNED.md)
- 工程构建配置：[project.yml](project.yml) | 云端流水线：[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)

---

## 🧪 最近一次自动化门禁状态 (Latest Verification Gate)
<!-- AGY:REGRESSION:START -->
> 🟢 **[PASS]** `GlassMPV v0.1.0-beta.19`（`mistriver-lab/GlassMPV-Public` @ `c26c841`，CI Run `46594611373`，总耗时 `10m58s`）iOS 模拟器 `GlassMPVTests` 62/62 通过（`Executed 62 tests, with 0 failures (0 unexpected) in 46.736 (47.956) seconds`，含新增 `testHDR10PQZeroBlackNoNaNAndFlowAnomalyTelemetry` 真机黑电平 PQ 防 NaN 与异常遥测回归用例）且 Release `iphoneos` 打包全绿，交付 `dist/GlassMPV-0.1.0-beta.19-b64-unsigned.ipa`（`4,009,056` bytes，`CFBundleIdentifier=com.glassmpv.player`，`CFBundleShortVersionString=0.1.0`，`CFBundleVersion=64`，含 `Assets.car`，0 个 `.glsl` 着色器）；主仓本地 `pytest tests/test_project_integrity.py -v`（`6 passed in 0.33s`）PASS
<!-- AGY:REGRESSION:END -->
- **门禁评级**：🟢 [PASS]（本地 `pytest 6/6`、远程 macOS `GlassMPVTests 62/62` 与 Release Beta IPA 交付均已绿灯）
- **交付与工作区归档**：
  - 最新交付 IPA：`dist/GlassMPV-0.1.0-beta.19-b64-unsigned.ipa`（`4,009,056` bytes）。
  - 最新实机定因日志：`GlassMPV-Log-20261201-142751.txt`。
- **待办清单**：
  - [x] 完成 `v0.1.0-beta.19 (Build 64)` HDR10 PQ 防花屏加固 + 30s 深缓冲防卡顿 + 光流异常/缓冲等待诊断遥测，CI Run `46594611373`（62/62 PASS，`10m58s`）。
  - [x] 下载校验 `dist/GlassMPV-0.1.0-beta.19-b64-unsigned.ipa`（`4,009,056` bytes）并投递至微信「文件传输助手」。
  - [ ] 用户安装 `v0.1.0-beta.19-b64` 真机实测：验证夸克 4K HDR10 在线补帧无花屏、播放期间缓冲顿挫改善表现，并回传含 `[remote][flow-anom]` / `[remote][stall]` 的最新日志。
