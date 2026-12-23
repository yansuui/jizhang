# iOS 全应用「有数风格 + iOS 26 原生液态玻璃」UI、布局与动效重构设计

> 日期：2026-12-23
> 目标端：`clients/ios/`（SwiftUI，最低支持 iOS 17.0，编译 SDK 升级为 Xcode 26 / iOS 26 SDK）
> 范围：iOS 全应用视觉设计系统、多套精选色彩主题、统一动效引擎、iOS 26 原生可收缩液态玻璃导航栏、全部核心主页面与二级页面视觉重构、桌面小组件主题联动、GitHub Actions `macos-26` CI 升级。

---

## 1. 背景、目标与约束

### 1.1 目标
借鉴「有数」App 的清爽高颜值卡片美学（明快的主题氛围渐变顶栏、跨层悬浮白色大总览卡、黑底胶囊/主题下划线筛选条、多色横向分段占比条、带游标动画进度条、双列卡片与白描边贴纸陈列柜）与丰富的多套色彩主题，并结合 **iOS 26 原生可收缩液态玻璃（Liquid Glass）**，对本仓库 iOS 客户端进行全应用级别的 UI、布局与交互动效重构。

### 1.2 必须遵守的项目红线
1. **账务口径零改动**：金额全程整数分（`Int64`）、时间戳毫秒 epoch，所有余额、每日小计、分类占比、月度趋势、四用途资金汇总均严格消费服务端权威返回，禁止客户端重算替代。
2. **会话与安全隔离**：严格保留 `APIClient.identity` 会话隔离、`ledgerRevision` 写入广播刷新、`NativePresentationQueue` 队列与每日提醒/深度链接/AI 草稿确认流程。
3. **免付费开发者账号约束**：所有主题持久化以 `UserDefaults.standard` 为主存储，绝不依赖付费 Apple Developer App Group Entitlement 作为运行前提；仅在 App Group 容器可用时同步主题给桌面小组件。
4. **无第三方依赖**：保持纯 SwiftUI + Apple 原生框架（SwiftUI / Charts / Vision / WidgetKit），新增或删除 `.swift` 文件后必须运行 `python3 clients/ios/scripts/generate_project.py` 同步 `Jizhang.xcodeproj`。
5. **向后兼容**：使用 `#available(iOS 26.0, *)` 隔离所有 iOS 26 专属 API（`Tab` + `.tabBarMinimizeBehavior(.onScrollDown)`、`.glassEffect(...)`、`GlassEffectContainer`、`.scrollEdgeEffectStyle(.soft, for: .top)`），在 iOS 17–18 提供无崩溃、高还原度降级样式。
6. **无障碍兼容**：所有自定义动效读取 `@Environment(\.accessibilityReduceMotion)`，当系统开启「减弱动态效果」时自动收敛为低位移柔和淡入。

---

## 2. 架构与模块划分

将设计系统与页面实现清晰解耦，避免把 `LedgerUI.swift` 堆成巨石文件：

```text
clients/ios/
├── Shared/
│   ├── AppTheme.swift                         # 6 套多彩主题模型、完整语义色板、ThemeStore 与 Widget 主题同步
│   └── LedgerWidgetViews.swift                # 小组件背景与色板接入 AppThemePreset
├── Jizhang/
│   ├── Core/DesignSystem/
│   │   ├── MotionSystem.swift                 # 弹簧曲线、RollingMoneyText、SpringCardButtonStyle、StaggeredAppear
│   │   ├── LiquidGlass.swift                  # iOS 26 .glassEffect / GlassEffectContainer 与 iOS 17/18 降级封装
│   │   ├── AtmosphericHeader.swift            # 顶部弹性氛围渐变头 + 跨层悬浮总览卡容器
│   │   ├── DataVisualizationComponents.swift  # SlidingFilterBar、CursorProgressBar、SegmentedRatioBar、StatusBadgePill
│   │   └── ThemeSettingsView.swift            # 可视化多主题预览与浅/深色外观切换中心
│   ├── App/
│   │   ├── JizhangApp.swift                   # 注入 ThemeStore、preferredColorScheme、iOS 26 原生可收缩液态玻璃 TabView
│   │   ├── LoginView.swift                    # 统一主题氛围头、圆角表单卡片与按压回弹
│   │   └── RegistrationView.swift             # 统一主题氛围头、圆角表单卡片与按压回弹
│   └── Features/
│       ├── Home/ (HomeView, LedgerUI)         # 跨层资产总览卡、本月收支分段条、2x2 多彩快捷网格、最近账单卡
│       ├── Bills/ (BillsView, LedgerBillDetailCard, LedgerTransactionEditor, BillImageImportView)
│       ├── Plan/ (PlanView, PlanEditorViews, PlanHistoryViews, LedgerFundRecords, LedgerUnclassifiedBills)
│       ├── My/ (MyView, LedgerItemsView, LedgerStatisticsView, LedgerCatalogViews, NativeItemPhotoView 等)
│       └── Assistant/ (AssistantView, AssistantWorkspaceViews, AssistantResultPresentation, AssistantTraceView)
└── JizhangTests/
    └── AppThemeTests.swift                    # 主题枚举、完整色板、持久化、外观模式与降级逻辑单元测试
```

---

## 3. 设计详述

### 3.1 第 1 部分：主题色彩体系与动效引擎

#### 3.1.1 多套主题预设（`Shared/AppTheme.swift`）
定义 `AppThemePreset: String, CaseIterable, Identifiable, Codable`（6 套精选主题）与 `AppAppearanceMode: String, CaseIterable, Identifiable, Codable`（`system` / `light` / `dark`）：

| Preset Key | 中文名 | 浅色顶部氛围渐变 | 主强调色（浅/深） | 5 色图表色板基调 |
|---|---|---|---|---|
| `lime`（默认） | 青柠有数 | `#CCF54C` → `#EEF9C4` | `#16794B` / `#A8E635` | 青柠绿、暖琥珀、松石青、翡翠绿、天际蓝 |
| `sky` | 晴空冰川 | `#A6DCFF` → `#E4F4FF` | `#0F62C5` / `#64B5FF` | 钴蓝、薄荷青、丁香紫、暖杏黄、湖水蓝 |
| `sunset` | 暖阳琥珀 | `#FFD099` → `#FFF1DE` | `#C85A17` / `#FF9F5A` | 珊瑚橘、琥珀金、赤陶红、鼠尾草绿、暖莓紫 |
| `lavender` | 暮光薰衣 | `#D7C4FF` → `#F2EBFF` | `#6342C7` / `#B699FF` | 紫罗兰、湖蓝、桃粉、薄荷青、暖金 |
| `berry` | 莓果珊瑚 | `#FFC2D6` → `#FFF0F5` | `#C42B64` / `#FF7AA8` | 覆盆子粉、珊瑚橘、紫丁香、青绿、浅金 |
| `graphite` | 极简石墨 | `#DCE1E7` → `#F2F4F6` | `#181A1B` / `#D6DCE2` | 石墨黑、钛银灰、钢青蓝、柔和琥珀、苍绿 |

每套 `AppThemePalette` 根据 `ColorScheme` 动态提供完整语义 Token：
- `headerGradient`: `[Color]`（浅色清透高明度渐变；深色为低明度深邃氛围晕染，确保白字高对比度）
- `headerInk`: 顶部氛围头上的主文字与图标颜色（浅色用深炭黑 `#141715`，深色用纯白）
- `canvas`: 画布背景色（浅色暖灰 `#F5F6F3`，深色 `#0D0F0E`）
- `cardSurface`: 主卡片表面色（浅色 `#FFFFFF`，深色 `#181B19`）
- `cardBorder`: 卡片细描边（浅色 `black 0.04`，深色 `white 0.08`）
- `elevatedRow`: 内嵌子行底色（「智能发现」与账户子行：浅色 `#F3F5F1`，深色 `#222623`）
- `accent` / `accentSoft`: 品牌主强调色及其柔和填充色（12% 不透明度）
- `pillActiveBackground` / `pillActiveForeground`: 选中胶囊高对比色（浅色纯黑底白字 `#141715` / `#FFFFFF`；深色纯白底黑字 `#F3F5F2` / `#141715`）
- `chartPalette`: 固定 5 色数组（用于横向分段占比条、分类占比、趋势图、四用途色）
- `incomeTint` / `expenseTint` / `warningTint`: 语义金融色，保证收入、支出、告警在任何主题下均清晰可辨
- `itemStatusColor(_ status: LedgerItemStatus)`: 在用（主题亮绿）、闲置（暖琥珀）、售出（天青）、退役（中性灰）

#### 3.1.2 `ThemeStore` 持久化与小组件同步
- `@MainActor final class ThemeStore: ObservableObject` 通过 `.environmentObject(themeStore)` 注入 `JizhangApp` 根视图；
- 保留 `AppTheme.accent` 静态兼容入口（读取当前激活主题的强调色），防止未显式读取环境的辅助类型编译中断，同时所有主视图订阅 `@EnvironmentObject var theme: ThemeStore` 实现切换主题时全 App 实时重绘；
- 写入 `UserDefaults.standard`（key: `jizhang.theme.preset`、`jizhang.theme.appearance`）；
- 若 `UserDefaults(suiteName: LedgerWidgetSnapshotStore.appGroupIdentifier)` 可用，则镜像写入 `jizhang.theme.preset` 并调用 `WidgetCenter.shared.reloadAllTimelines()`，让主屏小组件同步切换渐变背景与色板。

#### 3.1.3 统一动效与交互组件库
- **`MotionSystem.swift`**：
  - `AppMotion.snappy`：`Animation.spring(response: 0.28, dampingFraction: 0.82)`（筛选胶囊/下划线滑动、按压回弹、切换开关）
  - `AppMotion.smooth`：`Animation.spring(response: 0.42, dampingFraction: 0.86)`（卡片展开、进度条填充、模式切换重排）
  - `AppMotion.gentle`：`Animation.spring(response: 0.52, dampingFraction: 0.88)`（列表卡片交错渐入）
  - `RollingMoneyText`：封装 `.contentTransition(.numericText())` + `.monospacedDigit()` + `.animation(AppMotion.snappy, value: text)`（减弱动态效果时关闭过渡）
  - `SpringCardButtonStyle`：按压时缩放 `0.97` + 极轻亮度变化 + `.sensoryFeedback(.impact(flexibility: .soft, intensity: 0.5), trigger:)`
  - `StaggeredAppearModifier`：支持按索引轻量错峰渐入（上限延迟 `0.28s`，避免长列表拖慢交互）
- **`AtmosphericHeader.swift`**：
  - `AtmosphericHeaderBackdrop`：读取顶部 `GeometryReader` 滚动偏移，下拉时弹性放大并保持圆润底部衔接，上滑时渐隐过渡到系统导航栏；
  - `HeroOverviewCard`：纯白/深灰 `26pt` 大圆角卡片，带轻柔环境阴影与描边，以负顶距跨层叠加在氛围头下沿。
- **`DataVisualizationComponents.swift`**：
  - `SlidingFilterBar`：泛型筛选条，支持 `.blackPill`（黑底胶囊）与 `.underline`（粗体文字 + 底部主题色短条）两种样式，通过 `@Namespace` + `matchedGeometryEffect` 实现丝滑弹簧跟随与 `.sensoryFeedback(.selection, trigger:)`；
  - `CursorProgressBar`：圆角轨道 + 平滑动画填充段 + 填充末端顶部小三角游标（`▼`），支持自定义高度、色值与目标标记；
  - `SegmentedRatioBar`：横向多色圆角分段占比条（段间 `3pt` 留白）+ 下方带竖色条标记（`3pt × 12pt`）的双列或流式图例；
  - `StatusBadgePill`：带 `6pt` 状态圆点的浅色圆角状态徽章（用于物品状态、退款/待核对标签等）。

---

### 3.2 第 2 部分：iOS 26 原生液态玻璃导航壳与 CI 升级

#### 3.2.1 `LiquidGlass.swift`
- `View.jizhangGlassSurface(in shape: Shape, tint: Color? = nil, interactive: Bool = true)`：
  - `if #available(iOS 26.0, *)`：调用原生 `.glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: shape)`（按 `interactive` 附加 `.interactive()`）；
  - `else`：使用 `.background(.ultraThinMaterial, in: shape)` + 顶部亮白渐变细描边 + 轻阴影降级。
- `JizhangGlassGroup(spacing: CGFloat, content:)`：
  - `if #available(iOS 26.0, *)`：包裹在 `GlassEffectContainer(spacing: spacing)` 内，支持子元素通过 `jizhangGlassID(_:in:)`（封装 `.glassEffectID(_, in:)`）实现液态形变融合；
  - `else`：普通布局容器透传。
- `View.jizhangSoftScrollEdge()`：iOS 26 调用 `.scrollEdgeEffectStyle(.soft, for: .top)`，低版本 no-op。
- **使用边界**：大面积信息卡片使用纯白/深灰高对比表面保证数字易读性；液态玻璃仅用于底部导航栏、顶部/底部悬浮操作按钮、物品模式切换器、悬浮详情卡底部动作胶囊与 AI 对话悬浮输入栏。

#### 3.2.2 `MainTabView` 原生可收缩液态玻璃底部导航
- 保留 5 个 Tab：`首页 (home)`、`账单 (bills)`、`计划 (plan)`、`AI 助手 (assistant)`、`我的 (my)`；
- `if #available(iOS 26.0, *)`：
  - 使用 iOS 18+/26 声明式 `Tab(title, systemImage: symbol, value: tab)` 语法；
  - 在 `TabView` 上应用 `.tabBarMinimizeBehavior(.onScrollDown)`，实现下滑自动收缩为左下角单图标液态胶囊、上滑/回顶/轻点自动展开；
  - 保留原有 `selectedTab` 绑定、`JizhangDeepLink`、小组件快照同步、每日提醒与 `NativePresentationQueue` 全部状态机。
- `else`（iOS 17–18）：保留原有 `TabView(selection: $selectedTab)` + `.tabItem` 实现。

#### 3.2.3 CI 升级（`.github/workflows/ios.yml`）
- `runs-on: macos-15-intel` → `runs-on: macos-26`；
- 移除 `sudo xcode-select --switch /Applications/Xcode_16.4.app/Contents/Developer` 步骤，直接使用 `macos-26` 镜像默认的 Xcode 26.x（含 iOS 26 SDK 与 iOS 26 模拟器运行时）；
- 现有 `clients/ios/scripts/ci-build.sh` 与 `select_simulator.py` 自动适配 iOS 26 SDK 并产出 XCTest 报告、`Release-iphoneos` 未签名 IPA 与模拟器启动图 `launch.png`。

---

### 3.3 第 3 部分：核心 5 大主页面重构

#### 3.3.1 首页（`HomeView.swift`）
- **结构**：`ScrollView` + `AtmosphericHeaderBackdrop` + `HeroOverviewCard`；
- **跨层「资产总览卡」**：
  - 顶部标题「资产总览」+ 余额显隐按钮（眼睛图标带触感反馈）+ 主题色微光角标；
  - 超大 `RollingMoneyText` 展示服务端 `totalBalanceCents`（支持 `.privacySensitive()`）；
  - 细分隔线下方为 2 列核心资产指标（**总资产** / **总负债**），每列下方配迷你横向进度条反映资产/负债占比；
  - 内嵌 `elevatedRow` 浅灰圆角行展示前 3 个主要账户名称与余额，底行「查看全部账户 ›」跳转 `LedgerAccountsView`。
- **本月收支节奏卡**：大号滚动收入/支出数字 + `SegmentedRatioBar` 双色横向收支比例条 + 口径小字说明（含工资与退款）。
- **2×2 多彩快捷宫格**：`图片识账`、`四用途资金`、`收支统计`、`物品陈列`（首次在首页提供「物品」直达入口），每格采用主题色板协调色徽章 + `SpringCardButtonStyle`。
- **最近账单卡片**：纯白圆角大卡，每条记录带圆形彩色分类徽章、时间标签、备注与等宽金额，点击弹起升级后的居中悬浮账单详情卡。

#### 3.3.2 账单（`BillsView.swift` + `LedgerBillDetailCard.swift`）
- 保留统一单 toolbar 规范（左上「识图」+ 右上「+」，push 子页自动让位返回键）；
- **顶部氛围筛选区**：
  - `SlidingFilterBar(.blackPill)` 快速切换 `本月 / 上月 / 近30天 / 自定义`（自定义弹出原有日期范围选择 sheet）；
  - 右侧液态玻璃搜索/筛选按钮展开搜索框与活跃筛选胶囊（账户/分类/标签可一键清除）。
- **按日独立圆角卡片流**（从系统 `List` 升级为 `ScrollView` + `LazyVStack`，兼容下拉刷新与底部「加载更多」分页校验）：
  - 每天为一张纯白/深灰圆角卡片：卡头展示日期（含今/昨/周几）与服务端权威每日收支小计徽章（严禁客户端累加，失败仍保留显式 `summaryError` 提示）；
  - 卡片内每条账单含彩色分类徽章、名称/备注、`HH:mm` 精确时间、账户与退款标签、等宽金额，带按压微缩反馈。
- **悬浮详情卡（`LedgerBillDetailCard`）**：大圆角高质感卡片 + 顶部类型色彩徽章 + 清晰信息分块 + 底部 `JizhangGlassGroup` 液态玻璃操作胶囊（编辑 / 关联退款 / 删除）。

#### 3.3.3 计划（`PlanView.swift`）
- **跨层「四用途总览卡」**：
  - 汇总四用途当前结转总余额（`RollingMoneyText`）+ 顶部双胶囊操作按钮（`+ 收入分配`、`分配记录与核对`，保留原 `accessibilityIdentifier("plan.addIncome")` 与 `"plan.history"`）；
  - **四色横向 `SegmentedRatioBar`** 直观展现 成长 / 应急 / 必要 / 随心 的余额分布 + 竖色条图例。
- **待核对提醒卡（「智能发现」风格）**：当 `!coverage.complete` 时，以闪烁图标头 + 可折叠卡片 + 内嵌圆角子行呈现待分配工资、未归类账单、退款待核对，一键跳转处理。
- **四用途 2×2 双列色彩网格**：4 张紧凑圆角卡片同屏呈现，每张含彩色图标徽章、用途标题、大号滚动余额、已分配/已支出小字与 **`CursorProgressBar` 剩余占比游标进度条**，点击回弹进入 `LedgerFundDetailView`。
- **收入分配比例卡**：内置 4 色比例预览条 + 清晰比例行 + 胶囊按钮「修改分配比例」（保留 `accessibilityIdentifier("plan.editRatios")`）+ 历史参考卡片。

#### 3.3.4 物品（`LedgerItemsView.swift`）
- **跨层「物品资产总览卡」**：
  - 上半区左右双 KPI：`累计购入金额` + `当前每日成本`（`RollingMoneyText`）；
  - 下半区 4 列状态分布：**在用 / 闲置 / 售出 / 退役** 件数 + 对应状态色迷你进度条；保留服务端统计口径说明。
- **双控制工具条**：
  - 左侧 `SlidingFilterBar(.underline)` 按状态筛选（`全部 / 在用 / 闲置 / 售出 / 退役`），短条下划线弹簧跟随；
  - 右侧 `JizhangGlassGroup` **「卡片网格 ↔ 贴纸陈列柜」模式切换器**，带 `matchedGeometryEffect` 平滑重排动画。
- **模式一：双列物品卡片网格（`LazyVGrid` 2 列）**：
  - 每张卡片左上角展示物品真实照片/抠图缩略图（通过认证 `APIClient` 轻量缓存加载，无图时用柔和彩色图标占位），右上角 `StatusBadgePill` 状态圆点胶囊；
  - 中部物品名、购入价与已持有天数（`¥xxxx · xxx 天`）；
  - 底部突出 `¥xx.xx/天` 日均成本 + **`CursorProgressBar` 持有进度条**（按持有天数映射平滑进度可视化）。
- **模式二：赛博贴纸陈列柜（`LazyVGrid` 3 列）**：
  - 极简留白陈列舞台，已上传照片/抠图的物品自动渲染**粗白贴纸描边（`stroke`）+ 柔和立体投影**，底部配半透明迷你胶囊显示品名与日均成本；点击微幅弹性反馈进入详情。
- **物品详情页（`LedgerItemDetailView`）**：
  - 顶部展示舞台居中放大呈现白边贴纸/照片 + 品名 + 超大日均成本与总价/持有天数；
  - 下方圆角卡片展示「持有与成本」（3 列核心指标 + `CursorProgressBar` + 售出盈亏复盘）、「基础属性」、「关联账单」与「照片与 AI 抠图」操作卡。

#### 3.3.5 收支统计（`LedgerStatisticsView.swift`）
- 顶部 `SlidingFilterBar(.blackPill)` 切换 `本月` / `近 30 天`；
- **支出总览与结构卡**：大号原始支出 / 退款收入滚动数字 + **`SegmentedRatioBar` 多色分类横向分段占比条**（取 Top 4 + 其余聚合着色）+ 竖色条图例；
- **分类排行卡片**：每个分类带专属主题调色点、金额、百分比与平滑填充进度条；
- **近 6 个月趋势卡**：Swift Charts 圆角双色柱状图（随主题 `chartPalette` 联动），支持点击/选中月份高亮并弹出悬浮数据气泡，下方展示紧凑月度明细卡。

---

### 3.4 第 4 部分：AI 助手、我的（主题中心）、二级页与小组件联动

#### 3.4.1 AI 助手（`AssistantView` + `AssistantWorkspaceViews` + `AssistantResultPresentation`）
- **会话列表页**：顶部主题氛围「智能发现」欢迎卡（闪烁图标 + 能力摘要 + 未配置提示条）；会话按「今天 / 昨天 / 更早」以圆角白卡分组呈现，内嵌浅灰圆角行与按压回弹；新建对话按钮采用液态玻璃悬浮胶囊。
- **对话工作区**：用户消息气泡随主题强调色联动，AI 回复与草稿确认卡片、执行轨迹卡片统一升级为新圆角卡片层级，底部输入框升级为液态玻璃浮层胶囊。**所有 SSE 流式解析、草稿二次确认、每日复盘跳转、单图上传与 Live Activity 逻辑保持不变。**

#### 3.4.2 我的（`MyView.swift`）与主题中心（`ThemeSettingsView.swift`）
- **顶部主题氛围个人卡**：展示用户名、管理员徽章、服务器地址；卡片底部内嵌**「主题与外观」快捷预览条**（展示当前主题名 + 5 色圆点 + 外观标签，点击进入 `ThemeSettingsView`）。
- **可视化主题中心（`ThemeSettingsView`）**：
  - 顶部实时迷你预览卡（模拟「有数」氛围头 + 资产数字 + 游标进度条 + 黑底胶囊，切换主题瞬间全界面平滑动画过渡）；
  - 6 套精选主题采用 **2×3 可视化色板卡网格**（渐变顶条 + 名称 + 5 色调色点 + 弹簧选中对勾）；
  - 外观模式使用 `SlidingFilterBar(.blackPill)` 三段切换：`跟随系统 / 浅色 / 深色`。
- **菜单卡片化**：保留「AI 助手」「账号管理」「账本资料」「计划与记录」「数据管理」「手机（桌面小组件）」「退出登录」全部入口，改为统一呼吸感的圆角白卡分组 + 主题协调色微图标徽章。

#### 3.4.3 二级页面、编辑器与小组件统一收口
- **二级列表与详情**：`LedgerAccountsView`、`LedgerCatalogViews`（分类/标签/工资/周期/待确认/转账/回收站/旧月计划/旧预算）、`LedgerFundDetailView`、`PlanHistoryViews` 统一接入 `ThemeStore` 画布色、大圆角卡片与彩色微徽章。
- **表单与审核页**：`LedgerTransactionEditor`、`BillImageImportView`、`NativeCSVImportView`、`NativeBatchImportView`、`ProviderSettingsView`、`LoginView`、`RegistrationView` 统一套用主题强调色、圆角卡片表面与按压回弹按钮，确保全 App 无视觉断层。
- **桌面小组件（`LedgerWidgetViews.swift`）**：`LedgerWidgetBackground` 与 `LedgerWidgetPalette` 读取 `AppTheme.sharedWidgetPreset()` 对应的渐变与色板，App 切换主题后自动刷新时间线。

---

## 4. 验证与回归策略

1. **工程同步检查**：每次增删 `.swift` 文件后运行 `python3 clients/ios/scripts/generate_project.py`，确认 `Jizhang.xcodeproj` 干净无缺失文件。
2. **新增单元测试（`JizhangTests/AppThemeTests.swift`）**：
   - 覆盖 6 套 `AppThemePreset` 浅/深色 `chartPalette` 数量与非空合法性；
   - 覆盖 `ThemeStore` 默认主题（`.lime`）、默认外观（`.system`）、持久化读写及无效 rawValue 兜底回退；
   - 覆盖小组件主题读取兜底（无 App Group 容器时安全回退 `.lime`，不崩溃）。
3. **既有测试零回归**：保持全部已有 XCTest（账务契约、每日小计、退款、转账、小组件快照、AI 状态机/SSE/轨迹、多图 OCR、通知与队列）完整通过，保留全部既有 `accessibilityIdentifier`（如 `plan.addIncome`、`plan.history`、`plan.editRatios` 等）。
4. **CI 实机级构建与视觉证据**：升级 `.github/workflows/ios.yml` 到 `macos-26` 后，通过 GitHub Actions 完整跑通 `xcodebuild test` + `Release-iphoneos` 未签名 IPA 打包 + iOS 26 模拟器启动截屏（`launch.png`）与小组件预览图导出。
5. **文档同步**：实现完成后同步更新仓库根目录 `PROJECT.md` 的 iOS 客户端章节、CI 环境说明与变更记录。
