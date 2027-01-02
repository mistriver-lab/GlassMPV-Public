# GlassRead 阅读页标杆交互规范（Reader Interaction & Overlay Spec）

> 适用范围：`GlassReadSources/Reader/**`
> 对标标杆：**微信读书、番茄小说、Apple Books、起点读书、Legado（开源阅读）**
> 治理原则：**所有阅读页浮层显隐、手势拦截、翻页锁定与弹窗切换，必须收敛到单一确定性状态机（`ReaderInteractionState`），禁止用零散布尔开关各自为政。**

---

## 1. 核心状态机（Single Source of Truth）

阅读页任意时刻仅允许处于以下 **3 种顶层覆盖态（`ReaderOverlayMode`）** 之一，外加至多 **1 个互斥二级弹窗（`ReaderModalSheet?`）**：

| 状态 | 含义 | 正文翻页/滚动/链接 | 硬件音量键翻页 | 系统状态栏 | 底部 Home Indicator | 听书悬浮条 |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| `.reading`（无弹窗） | 纯净沉浸阅读 | **放行** | **放行**（非滚动/非听书） | 隐藏 | 自动淡隐 | 听书时显示 |
| `.menu`（无弹窗） | 顶底悬浮主菜单 | **完全锁定** | **锁定** | 显示 | 显示 | 隐藏 |
| `.appearance`（无弹窗） | 底部实时排版面板 | **完全锁定** | **锁定** | 隐藏（保留上半屏净空） | 显示 | 隐藏 |
| 任意 `activeSheet != nil` | 原生二级弹窗（目录/更多设置/听书设置/换源/缓存/段评） | **完全锁定** | **锁定** | 显示 | 显示 | 隐藏 |

> **契约落点**：`GlassReadSources/Reader/ReaderInteractionContract.swift` 中的 `ReaderOverlayMode`、`ReaderModalSheet`、`ReaderInteractionState`。

---

## 2. 标杆对齐的 8 条强制交互铁律

### 规则 1：菜单/面板展开时，底层正文 100% 锁死（防穿透翻页与误滚）
- **标杆一致**：微信读书、番茄小说、Apple Books、起点读书、Legado 在菜单或设置浮层展开时，均禁止底层翻页、滚动、点链接。
- **工程双保险**：
  1. **SwiftUI 层**：分页容器（`PageTurnContainerView`）与滚动容器（`scrollModeReader`）统一绑定 `.allowsHitTesting(interactionState.allowsPageInteraction)`，滚动容器额外绑定 `.scrollDisabled(!interactionState.allowsPageInteraction)`。
  2. **UIKit 层**：`ReaderHostViewController` 暴露 `isInteractionLocked: Bool`，锁定时禁用 `UITapGestureRecognizer`、`UIPanGestureRecognizer`、内置 `UIPageViewController` 手势与内部 `UIScrollView.isScrollEnabled`，并复位任何未完成的拖拽。
  3. **覆盖拦截层**：`.menu` 与 `.appearance` 浮层底部均铺设全屏透明拦截层（`Color.clear.contentShape(Rectangle())`），显式吸收点击与 `DragGesture`，确保触摸零穿透。

### 规则 2：菜单/面板展开时，点击正文空白区任意位置 = 立即收起
- **标杆一致**：微信读书 / 番茄 / Apple Books 下，菜单打开后点击正文可见区的左侧、中央或右侧，唯一行为是**关闭菜单回到沉浸阅读**，绝不会触发上一页/下一页或正文段评链接。
- **附加手感**：底部排版面板（`ReaderAppearanceDock`）支持顶部拖拽条区域向下轻扫收起。

### 规则 3：排版主面板 vs「更多设置」严格分层（根治高度塌陷）
- **标杆一致**：番茄小说 / 微信读书 / 起点读书将高频可视化项（亮度、字号、预设、纸色、字体、翻页方式）留在底部紧凑浮层以便实时看正文效果；低频与精细调节项（行距、段距、边距、热区图示、OLED 护眼微调、防熄屏、净化、繁简、评论开关）归入独立的原生二级 Sheet。
- **禁止反模式**：严禁在 `VStack { Color.clear; Dock }` 中把无最小高度的 `ScrollView` 内联塞进已占近半屏的悬浮面板（会导致 SwiftUI `VStack` 均分提议将内联 `ScrollView` 压成 `0pt`，表现为“点开啥也没有”）。
- **标准实现**：
  - `ReaderAppearanceDock` 通过 `ZStack(alignment: .bottom)` 锚定底部，不与透明点击关闭层竞争高度；
  - 点击右上角「更多」立即打开原生 `ReaderMoreSettingsSheet`（`.sheet` + `.presentationDetents([.medium, .large])` + `.presentationBackgroundInteraction(.enabled(upThrough: .medium))`），同时隐藏底部 Dock 避免双层叠罗汉；半屏态调行距/段距/边距/暖光时，上半屏正文完整露出且实时重排；关闭「更多」后平滑回到排版面板。

### 规则 4：选章/换源/刷新/听书完成后自动回归沉浸态
- **标杆一致**：用户在目录选择章节、点击书签、完成换源、触发刷新本章或启动听书后，自动调用 `finishNavigationToReading()` 收起菜单进入沉浸阅读，无需用户再额外点一次屏幕关菜单。
- **例外保持**：在主菜单内点击「上一章 / 下一章」或拖动底部章节进度条松手后，**保持主菜单开启**，方便用户连续定位章节。

### 规则 5：滚动模式点击热区防误触
- **标杆一致**：上下滚动阅读时，轻点屏幕中央核心区（`x ∈ [0.18, 0.82], y ∈ [0.22, 0.78]`）才呼出主菜单，避免拇指在边缘滑屏或误碰顶底区域时频繁弹出菜单；菜单展开后则遵循规则 2，点任意空白立即收起。

### 规则 6：硬件音量键翻页边界
- 仅在 `volumeKeyPageTurnEnabled == true`、非滚动模式、非听书态、且 `interactionState.allowsPageInteraction == true` 时响应音量键翻页；打开菜单/排版/任意弹窗期间暂停硬件翻页。

### 规则 7：iOS 26 Liquid Glass 非嵌套规范
- 遵循 Apple iOS 26 HIG：**禁止 Glass-on-Glass（玻璃容器内再套 `.glassEffect`）**。
- 顶底独立浮岛按钮使用 `.glassEffect(.regular.interactive(), in: .circle/.capsule)`；`ReaderAppearanceDock` 外壳使用 `.glassEffect(.regular, in: .rect(cornerRadius: 28))`，其内部按钮采用柔和自适应胶囊填充而非二次嵌套 `.glassEffect`。

### 规则 8：系统状态栏与 Home Indicator 显隐规则
- 沉浸阅读态隐藏状态栏并自动淡隐底部 Home Indicator（`.persistentSystemOverlays(.hidden)`），避免小白条常亮遮挡页脚页码与时间电量；菜单或弹窗展开时立即恢复系统栏。
