# GlassRead 分模块治理与标杆对标规范（Modular Governance & Benchmark Roadmap）

> 版本基线：`GlassRead v0.1.0-beta.3`（Swift 6.0 / iOS 17+ / SwiftUI + UIKit 混合架构）
> 治理原则：**停止横向堆功能，按模块逐一拆解、对标标志性项目、先立几何/状态契约与行为级单测、再逐模块闭环验收。**

---

## 1. 基线问题审计（v0.1.0-beta.3 实证缺陷）

| 缺陷编号 | 线上表现 | 源码定位 | 根因分类 |
| :--- | :--- | :--- | :--- |
| **BUG-01** | 稀疏末页章节标题掉到屏幕正中央，末行文字沉底 | `ReaderPageViewController.swift` | `headerLabel` 未锁固定高度/抗拉伸优先级，`UITextView(isScrollEnabled=false)` 固有高度迫使 Auto Layout 拉伸顶栏 |
| **BUG-02** | 章末「查看本章说 · 参与书友讨论」按钮直接压住正文末行 | `ReaderPageViewController.swift` + `TextPaginationEngine.swift` | `reviewButton` 约束与 `textView` 区域重叠；分页器未为章末 CTA 预留高度；安全区测量口径双轨脱节 |
| **BUG-03** | 字体大小（及行距/字体/缩进）调节不生效 | `PageTurnContainerView.swift` + `ReaderView.swift` | SwiftUI 先传「旧 pages + 新 settings」覆写 `self.settings`，`.onChange` 重排后再传新 pages 时 `self.settings == settings`，若页数不变则 `needsRebuild == false` 静默丢弃刷新 |
| **BUG-04** | 调字号无实时预览且操作繁琐 | `ReaderMenuSheets.swift` | 全/半屏 `.sheet` 遮挡正文；缺少连续滑块、排版预设与段距控件 |
| **BUG-05** | 番茄式阅读体验缺失（滚动模式无法连续跨章、跨章停顿、手势/热区粗糙） | `ReaderView.swift` + `PageTurnContainerView.swift` | 单章分页模型无三章滑动预载；滚动模式仅渲染单章并依赖底部按钮翻章 |
| **BUG-06** | 番茄登录、书城浏览与双向同步体验脆弱 | `FanqieDiscoverView.swift` + `FanqieSyncService.swift` + `AccountWebLoginView.swift` | 登录需人工提取 Cookie；书城缺无限滚动与局部筛选；回写无重试队列与过期预警 |
| **BUG-07** | 测试仅覆盖源码字符串检查，缺乏行为级门禁 | `tests/test_glassread_features.py` | 缺少排版几何不变量、分页刷新 Token、UI 布局无重叠断言 |

---

## 2. 六模块分阶段治理与标志性标杆对标蓝图

### M1（P0 · ✅ 已完成本地重构与单测，待 CI 真机验收）：核心排版与分页引擎
- **归属源码**：
  - `GlassReadSources/Reader/TextPaginationEngine.swift`
  - `GlassReadSources/Reader/ReaderPageViewController.swift`
  - `GlassReadSources/Reader/PageTurnContainerView.swift`
  - `GlassReadSources/Reader/ReaderMenuSheets.swift`
  - `GlassReadSources/Reader/ReaderView.swift`（排版状态联动与悬浮底栏部分）
  - `GlassReadSources/Models/ReaderSettings.swift`
- **标志性对标项目与学习点**：
  1. **Readium Swift Toolkit（`readium/swift-toolkit`）**：视口安全区与正文绘制框单一真值（Single Source of Truth）度量模型，横竖屏与刘海/灵动岛零错位。
  2. **Legado 开源阅读（`gedoor/legado`）**：`TextChapter` / `TextPage` 确定性分页与章末附加视图空间预留机制。
  3. **微信读书 / 番茄小说**：底部半透明悬浮无遮挡排版面板（字号连续滑块 + `A-`/`A+` + 预设方案），调参时上方正文所见即所得实时重排。
- **M1 硬验收门禁**：
  - 任意稀疏页（哪怕仅 1 行正文），`headerLabel` 恒锁定于顶部固定高度（`18pt`），正文顶对齐，绝不下沉。
  - 带「本章说」的章末页，`textView` 与 `reviewButton` 严格上下分层（间距 `12pt`），分页器精确扣除 `reviewReservedHeight`，永不压字。
  - 引入 `paginationRevision: UUID` 驱动 `ReaderHostViewController` 刷新；无论总页数是否变化，任何字号/字体/行距/段距/边距/主题变更 100% 触发重绘。
  - `GlassReadCoreTests` 补齐布局无重叠、稀疏页顶栏不拉伸、同页数字号变更必刷新等 XCTest 行为断言。

### M2（P0/P1 · ✅ 已完成本地重构与单测，待 CI 真机验收）：番茄式阅读操作、翻页手感与无缝跨章
- **归属源码**：`PageTurnContainerView.swift`、`ReaderView.swift`、`ReaderSettings.swift`
- **标志性对标项目与学习点**：
  1. **番茄小说官方阅读器**：上下滚动模式无缝预加载下一章（无限连续阅读）、单手点击热区方案（全屏点击下翻 / 左右分区 / 自定义）、阅读内独立亮度条与防熄屏。
  2. **Legado 开源阅读**：三章预分页滑动窗口（`prevChapter / curChapter / nextChapter`），跨章翻页零白屏、零重复跳章。
- **M2 硬验收门禁**：
  - 上下滚动模式滑至章尾自动无缝拼接下一章并平滑更新进度与标题。
  - 覆盖/仿真/平移跨章无 `DispatchQueue.main.async` 重复触发，支持预分页无缝翻入下一章首页 / 上一章末页。
  - 阅读内支持热区配置、独立亮度调节、常亮防熄屏、目录内关键字检索。

### M3（P0 · ✅ 已完成本地重构与单测，待 CI 真机验收）：多级缓存、封面缓存与阅读稳定性底座
- **归属源码**：
  - `GlassReadSources/Services/OfflineCacheService.swift`
  - `GlassReadSources/Services/CoverImageCache.swift`
  - `GlassReadSources/Services/KeychainVault.swift`
  - `GlassReadSources/UI/BookCoverView.swift`
  - `GlassReadSources/UI/BackupAndCacheView.swift`
  - `GlassReadSources/Models/SourceConfig.swift`、`BackupWebDAVService.swift`、`ReaderView.swift`
- **标志性对标项目与学习点**：
  1. **番茄小说 / 微信读书**：L1 内存 LRU + L2 临时盘（`Caches/` 自动 LRU 配额）+ L3 永久离线库（`Application Support/` + `isExcludedFromBackup`），阅读时静默预缓存后 5~10 章。
  2. **Legado / 现代 iOS 最佳实践**：`NSCache` + 磁盘封面图缓存（替代裸 `AsyncImage`）、Single-Flight 并发请求去重、脏章内容质量拦截 + 阅读内「刷新本章」强制击穿缓存、Wi-Fi 批量下载守卫、Keychain 凭证隔离。
- **M3 硬验收门禁**：
  - 脏章/空章拒绝写入缓存；清理临时缓存（L2+封面）绝不误删永久离线书库（L3）。
  - 同章并发拉取仅触发 1 次网络请求（Single-Flight）；封面图二次打开零闪白。
  - Cookie / Token / WebDAV 密码自动迁入 Keychain 并从 `UserDefaults` 脱敏清除。

### M4（P1 · 下一阶段）：番茄生态链路（登录自动化 / 书城重构 / 同步状态机）
- **归属源码**：`AccountWebLoginView.swift`、`FanqieDiscoverView.swift`、`FanqieSyncService.swift`、`BookDetailView.swift`
- **标志性对标项目与学习点**：
  1. **番茄小说官方 App**：书城无限滚动分页、局部刷新筛选胶囊、榜单名次角标、书籍详情目录预览与书评区。
  2. **开源番茄 Cookie 保活与协议实践**：`WKWebView` 自动监听 Cookie/URL 闭环捕获 `sessionid + passport_csrf_token`，免人工点按钮；同步与回写独立状态机 + 失败指数退避重试 + 凭证过期主动提醒。

### M5（P1/P2）：阅读专业工具箱、多源正文净化与本地书导入
- **归属源码**：`LegadoRuleEngine.swift`、`ContentHTMLParser.swift`、`BookSourceModels.swift`、`DahuilangClient.swift`、`ReaderView.swift`
- **标志性对标项目**：**Legado（`gedoor/legado`）+ 爱阅书香**（正文净化去广告/去重复标题/繁简转换、书签/划词高亮笔记、自动阅读匀速滚屏、TXT/EPUB 本地书导入）。

### M6（P2）：书架追更红点、批量管理、阅读统计与听书/段评原生化
- **归属源码**：`BookshelfView.swift`、`BookshelfStore.swift`、`TTSService.swift`、`ReaderMenuSheets.swift`
- **标志性对标项目**：**轻阅读 / 番茄听书 / 微信读书**（追更红点与未读章数检测、书架批量管理、阅读时长统计、朗读段高亮联动翻页、段评原生半屏抽屉）。

---

## 3. 治理执行纪律

1. **单模块闭环**：每次仅推进一个模块（当前为 `M1`），完成「代码落地 → 行为单测 → 本地门禁通过 → CI 真机构建验证」后，再开启下一模块。
2. **契约优先**：所有布局尺寸、状态流转与同步协议优先以纯值类型（`ReaderLayoutMetrics`、`ReaderSettings`、状态枚举）建模，保证无 UI 依赖即可单测验证。
3. **Swift 6.0 严格并发**：所有新增与重构类型遵循 `Sendable` 与 `@MainActor` 边界，确保 GitHub Actions `Xcode 26+ / macos-15` 编译零错误。
