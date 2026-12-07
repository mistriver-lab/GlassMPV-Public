---
name: gemini-desktop-advisor
description: "ipa开发 (GlassMPV) 专属桌面端 Gemini.exe (4 Carbon + 高思考) 外脑联动流程。先用本地 read_device_log.py / swift_outline.py / pack_gemini_consult.py 压缩实机日志与代码片段，再通过 cua-driver UIA 派发至 PRO 账号桌面端 Gemini.exe 会诊，降低 macOS CI 试错与反重力额度消耗。Trigger phrases: 桌面外脑, Gemini.exe 会诊, 4 Carbon, 外脑联动, spatial2x, -19730, VideoToolbox 疑难, Metal 排错, avDelta 同步."
---

# GlassMPV 桌面端 Gemini.exe (4 Carbon + 高思考) 外脑联动流程

本技能基于 AGY-Bus 蓝图（`intent_20261203_145610_c2daab`）沉淀，专为 `ipa开发` (`GlassMPV`) 设计：**本地脚本先行压缩上下文 + `Gemini.exe`（PRO 独立额度池：4 Carbon / 4 Neon + 高思考）深度会诊 + 本地门禁验证闭环**。

---

## 1. 严格准入与禁行边界（防额度反噬）

- **保留在 Antigravity 本地处理（严禁调 `cua-driver` 联动桌面）**：
  - 查 CI 状态/下载 IPA（`ci_watch.py`）、读取/汇总实机日志（`read_device_log.py`）、提取符号大纲（`swift_outline.py`）、改版本号 / `STATE.md` / `CHANGELOG.md`、常规 SwiftUI 微调与单文件小修、本地 `pytest` / `swift_preflight.py`。
- **仅在以下高难场景触发桌面外脑会诊**：
  - 推送 macOS CI 前遇到 `.metal` Shader、`VideoToolbox` / ANE 光流、`avDelta` / `CADisplayLink` 音画同步、`spatial2x (-19730)` 熔断、Swift 6 并发死锁或 `FFmpegKit 9.0.2` 底层疑难；
  - 或同一编译/并发问题连续 2 轮本地未解，需要 `4 Carbon + 高思考` 进行深度架构与根因会诊。

---

## 2. 标准三步联动流程

### Step 1：本地打包极简会诊包（零截图、零全文件直读）

严禁把大日志文件或数百行 Swift 源码直接贴给外脑。先运行 `scripts/pack_gemini_consult.py`（底层自动联动 `read_device_log.py` 与 `swift_outline.py`）生成带工程硬约束的紧凑会诊包：

```powershell
# 示例 1：自动附带最新实机日志摘要 + 指定 Swift 符号片段，并写入剪贴板
python scripts/pack_gemini_consult.py `
  --topic "spatial2x -19730 熔断与高倍速降级策略排查" `
  --latest-log `
  -f "Sources/Engine/VTOpticalFlowEngine.swift:spatial" `
  -f "Sources/Engine/MetalRenderer.swift:L120-L185" `
  --clip

# 示例 2：输出到 scratch 文件供审阅或后续派发
python scripts/pack_gemini_consult.py `
  --topic "avDelta 与 DisplayLink 同步抖动分析" `
  --log "dist/GlassMPV-Log-latest.txt" `
  -f "Sources/Engine/AudioVideoSyncEngine.swift:avDelta" `
  --out ".gemini_consult_brief.md"
```

> 规则：`.swift` 支持 `path:符号关键词`（通过 `swift_outline.py` 自动定位并截取首匹配函数体）或 `path:Lstart-Lend`；`.metal` 支持关键词上下文锚定。默认总预算控制在 `12000` 字符内。

---

### Step 2：`cua-driver` UIA 精准派发 `Gemini.exe`（4 Carbon + 高思考）

实测已验证环境：
- **可执行路径**：`C:\Users\21920\AppData\Local\Google\Gemini\Gemini.exe`
- **可用模型**：`4 Hydrogen` / `4 Neon` / `4 Carbon`
- **思考等级**：`低` / `中` / `高`
- **额度隔离**：`Gemini.exe` (PRO) 与 Antigravity 走独立额度池。

#### 操控配方（窄化 UIA 树 + 增量 Diff，严禁全量树与频繁截图）

1. **定位或启动窗口**：
   - 调用 `list_windows(app="gemini")`；若未运行，调用 `launch_app(path="C:\\Users\\21920\\AppData\\Local\\Google\\Gemini\\Gemini.exe")`。
2. **窄化读取核心控件树（省 95% Token）**：
   - 调用 `get_window_state(pid=<pid>, window_id=<wid>, include_screenshot=False, query="发起新对话|为 Gemini 输入提示|打开模式选择器|停止回答|Gemini 说|复制")`。
3. **切换模型为 `4 Carbon` + 思考等级 `高`**：
   - 若需干净上下文，先点击 `"发起新对话"`；
   - 点击 `"打开模式选择器"`，选择 **`"4 Carbon"`**（或备选 `"4 Neon"`）及思考等级 **`"高"`**。
4. **投递会诊包并等待回答完成**：
   - 若会诊包已通过 `--clip` 写入剪贴板，优先用 `run_steps(foreground_fallback=True)` 聚焦 `"为 Gemini 输入提示"` 后 `hotkey(["ctrl", "v"])` + `press_key("return")`（短文本可直接 `type_text`）；
   - 等待 `"停止回答"` 节点消失（可用 `verify_state` 期望 `{"name": "停止回答", "gone": true}` 或 `get_window_state(since="latest", include_screenshot=False, query="停止回答|Gemini 说|复制")` 观察增量变化）；
   - 回读 `"Gemini 说"` 节点文本，或点击 `"复制"` 按钮后调用 `clipboard_read()` 获取完整 Markdown 回复。

#### 降级备选（Fallback）
- 若 `Gemini.exe` 桌面端出现登录失效、窗口无响应或 UIA 不可用，可切换至本地 CDP 备选工程：`C:\Users\21920\Desktop\gemini-web-bridge`。

---

### Step 3：方案回流与本地/云端门禁闭环

1. **本地落地**：由 Antigravity（`Hydrogen Medium` / `Neon Medium`）将外脑给出的最小修复方案精准合入代码。
2. **本地硬门禁先行**（推送前必跑）：
   ```powershell
   python scripts/swift_preflight.py
   python -m pytest tests/test_project_integrity.py tests/test_workflow_gates.py -v
   ```
3. **云端 CI 与 IPA 闭环**：
   - 推送后执行 `python scripts/ci_watch.py --watch`，单次阻塞等待 `xcodebuild test` 全绿并自动拉取 `GlassMPV-*-unsigned.ipa` 至 `dist/`。
