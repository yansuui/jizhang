# Jizhang 项目现状与开发文档

> 本文档是本仓库**唯一维护的项目现状总览**。新会话或任意 Agent 接手开发前，先读本文档即可了解项目有什么、做过什么、核心约束和构建方式；每次完成新功能或重要变更后，同步更新本文档对应章节与文末变更记录即可。

---

## 1. 项目概览与目录结构

私有自托管多用户邀请制记账系统（每账号独立 SQLite 账本与独立 AI 配置），Web 端、Android 端与鸿蒙壳工程均已退役，服务端纯 API 托管，唯一原生客户端为 **iOS（SwiftUI）**。

| 路径 | 职责 |
|---|---|
| `packages/shared/` | 纯 TypeScript 账务/日期/余额/平台账单解析规则（唯一计算口径来源） |
| `packages/server/` | Fastify (TypeScript ESM) API 服务、SQLite (`better-sqlite3`)、多用户认证与维护 CLI |
| `packages/cutout/` | 可选私有物品抠图推理服务（Python） |
| `clients/ios/` | SwiftUI / iOS 17+ 原生应用 + WidgetKit 桌面小组件（iOS 26 原生液态玻璃），无第三方依赖 |
| `deploy/`、`Dockerfile`、`docker-compose*.yml` | Docker 部署与 Caddy 反代配置（详见 `DEPLOY.md`） |

---

## 2. 已实现的核心功能

### 2.1 服务端（`packages/server` + `packages/shared`，前缀 `/api/v1`）
- **认证与多用户隔离**：邀请码注册（`/auth/register`）、Cookie 会话（`jizhang_session`）、写请求强制 `X-Requested-With: fetch`；`auth.db` 管身份与邀请码，各用户拥有独立账本 SQLite 文件与独立 AI 配置。
- **核心账务**：账单 CRUD（含 `daily-summary`、搜索、分页，以及基于 `runFinancialOperation` 单事务 `operationId` 幂等的批量创建 `POST /api/v1/transactions/batch`）、账户与派生余额（`/accounts/balances`）、两级分类、标签体系、账户间转账（`/transfers`）、回收站软删与恢复、周期账单与待确认生成、收支月度趋势与统计钻取。
- **收支报表（`GET /api/v1/stats/report`）** 使用 `kind=month|year|last30|custom` 和可选的精确 `accountId`。月度和年度可指定 `month=YYYY-MM`、`year=YYYY`，省略时取服务端北京时间。自定义使用 `start`、`end` 两个 `YYYY-MM-DD` 日期，包含首尾当天。服务端返回毫秒半开区间、上一期、收支和结余、增减额与变化率、两个分类排行及月度趋势。同一次 SQLite 只读事务覆盖全部汇总，账单逐行读取，工资按入账账户筛选，排除转账和软删除记录。原有分类和趋势接口继续服务其他页面和小组件。
- **四用途资金与理财规划**：独立工资记录（`/salaries`，按当期比例冻结发放）、四用途资金池（`/financial-funds/*`，成长/应急/必要/随心）、普通收入手动比例分配、退款自动按比例分配与历史退款核对、目标进度管理。（旧版「分配模板」已退役，历史模板名由迁移 022 折叠为账单标签。）
- **AI Provider 与助手体系**：
  - 可配置 AI Provider（`chat-completions` / `responses` / `anthropic` / `custom`），密钥用环境变量 `JIZHANG_AI_ENCRYPTION_KEY`（64 位 hex）经 AES-256-GCM 加密存库，绝不返回明文；支持 `/ai/models` 拉取模型列表与 `/ai/test` 测试连接。
  - AI 助手对话：原生 SSE 流式输出（含 OpenAI Responses 原生流式事件与单对象尾部恢复）、诊断执行轨迹（`trace`）、受信任原生跳转路由、草稿修改与确认续接、每日复盘。
  - **AI 助手执行步骤**（`GET /api/v1/assistant/conversations/:conversationId/generations/:generationId/trace`）返回有序的 `items` 和 `generationStatus`。流式和缓冲请求在实际调用模型时开始记录 `thinking` 处理耗时，后续记录工具和结果。仅记录诊断元数据，不记录模型私有推理。失败、停止、归档、重启中断在终态事务内关闭未结束步骤，已结束记录保持原状态。旧客户端可忽略新增字段。
  - AI 写操作一律**仅生成待确认预览/草案**，由用户显式确认后才经服务端事务入账；已支持单张账单图片识图草案（对话内 `draftImage`）、多图账单 OCR 文本批量解析（`POST /api/v1/ai/bill-ocr/parse`，纯文本 AI 逐图解析 + 跨图/账本疑似重复检测，最多 10 张图 / 100 条）、按日期范围的后台历史消费整理（`organization-runs`，最多 500 笔，可条件撤销）、月度聚合评价。
- **数据导入导出与物品资产**：账本 CSV 导入导出、微信 XLSX / 支付宝 CSV 单文件与 1–5 文件融合批量导入工作区（`import-batches`，两阶段 review/confirm 原子入账）、一致性 SQLite 备份、个人物品管理与可选私有抠图服务。

### 2.2 iOS 客户端（`clients/ios`）
- **视觉与动效体系（有数风格 + iOS 26 原生液态玻璃）**：
  - **6 套精选多彩主题 + 外观模式 + 高对比度按钮系统（`Shared/AppTheme.swift` + `ThemeSettingsView` + `ThemeButtons.swift`）**：青柠有数（默认）、晴空冰川、暖阳琥珀、暮光薰衣、莓果珊瑚、极简石墨，支持浅/深色与跟随系统，主存储于 `UserDefaults.standard`（免付费开发者账号依赖），App Group 可用时自动镜像同步给桌面小组件；内置 `onAccent` / `destructiveFill` / `onDestructive` 语义对比色、`JizhangGlassActionButton` 与 `JizhangProminentButtonStyle`（全 6 主题 × 浅/深色 WCAG 对比度 ≥ 4.5:1 单元测试覆盖）；
  - **共享动效与数据可视化底座（`Jizhang/Core/DesignSystem/`）**：弹性氛围渐变顶栏（`AtmosphericHeaderBackdrop`）、跨层悬浮总览卡（`HeroOverviewCard`）、数字滚动（`RollingMoneyText`）、黑底胶囊/主题下划线弹簧筛选条（`SlidingFilterBar`）、带游标进度条（`CursorProgressBar`）、多色横向分段占比条（`SegmentedRatioBar`）、按压回弹与交错入场（`SpringCardButtonStyle` / `StaggeredAppearModifier`），全套尊重 `accessibilityReduceMotion`；
  - **iOS 26 原生可收缩液态玻璃（`LiquidGlass.swift` + `MainTabView`）**：基于 `#available(iOS 26.0, *)` 启用原生声明式 `Tab` + `.tabBarMinimizeBehavior(.onScrollDown)`（下滑自动向左收缩为原生液态玻璃胶囊并自带系统防透底模糊）、`.glassEffect`、`GlassEffectContainer` 与上下双端 `.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])`，在 iOS 17–18 自动降级为原生材质与高光描边；
  - **全量 UI 审计共享底座（2026-12-24）**：补强石墨深色图表主色、浅色高亮/警示/收支色，`readableTint(_:on:minimumContrast:)` 按实际背景亮度调节任意分类/图表色，WCAG 计算包含前景透明度；状态胶囊联合解析文字与 tint 底色，避免叠色后对比度再次下降。氛围副标题正常参与纵向布局并使用命名滚动坐标空间；新增二级原生列表/表单画布与行底色修饰器、数字键盘「完成」工具栏、与主按钮等高的次按钮样式；Reduce Motion 禁用位移动画，脱敏数字不参与数字滚动。新增不依赖 Apple SDK 的色板校验脚本并接入 iOS CI；Swift 布局和状态回归测试已通过第 64 次 macOS/Xcode 构建。
  - **冷启动无感会话恢复与首页全局隐私持久化（`AppSession.swift` + `SessionRestoreSplashView` + `HomePrivacyStore`）**：冷启动若 Keychain 存在未过期会话与本地缓存身份则零等待直进主界面并后台静默校验 `/auth/me`（401 自动清理退回登录，离线/弱网不误踢；升级过渡无缓存身份时展示主题恢复页而非闪烁登录页），同时以服务端 `AuthenticatedUser.expiresAt` 兜底 Cookie 过期时间；首页资产总览「隐藏余额」开关持久化至 `UserDefaults`（`HomePrivacyStore`）并联动脱敏资产总览、本月收支与最近账单金额。
- **iOS UI 审计进度（2026-12-25）**：登录、注册与底层导航保留焦点和当前标签，应用失活时使用同窗口遮罩。首页脱敏同时隐藏金额和图表比例。共享按钮在忙碌时按禁用底色选择加载指示色，自定义分类等中间亮度的背景可切换至纯黑或纯白以达到 4.5:1 的文字对比度。计划页区分工资份额缺失、读取失败与真实零值。小组件区分全彩和系统着色模式。
- **审核与重试**：图片识账的批量选择只影响信息完整且无重复、退款提示的记录，逐笔选择独立保留。疑似退款按普通账单入账，关联退款需从原支出操作。横屏或辅助功能大字号下，审核摘要和操作区随列表滚动。文件导入重开时先读取批次状态再决定是否轮询，批次版本变化后清除过时选择，未知写入结果保留原确认内容。AI 草案编辑兼容服务端收支枚举和数字，日期保留毫秒整数或日历日期字符串，提交仍只生成待确认预览。超时或重试限流不会自动解除 AI 选择和提交冻结。
- **计划和导入列表**在翻页时刷新会丢弃旧页，未归类账单和待分配退款可以继续加载。按批次链接重开时匹配当前会话、对话和实际批次编号。同版本和分析状态下保留已加载页及勾选，分析完成后即使版本不变也会更新建议。默认分类与 AI 建议分开标注，建议须手动采用。确认回执的版本和写入条数须与原预览一致。计划、识账及文件导入的大额数字可在千分位换行。
- **AI 草案**的调整、确认和取消互斥，结果未明时只允许重试原操作。图片草案缺失日期需用户明确选择北京日历日期后再生成预览。批量草案编辑组件复用记账页的标签选择器，支持逐笔手动输入、选择已有标签和清空标签。账单分类按收支方向和末级分类筛选，新建分类的上级限一级支出分类。切换收支或退款身份不会自动清除已有退款关联。
- **AI 批量记账**（`transaction.batch-create`）支持 1–100 笔普通收支。对话展示摘要和前三笔，确认页展示全部明细、服务端合计和疑似重复来源。调整页按原顺序核对服务端参数，可逐笔修改、取消勾选或统一设置所选账户。行数不符、含退款关联、缺少必要字段或重复标记矛盾时禁止确认。用户修改后须重新预览并明确确认，工资、退款和转账仍走各自流程。
- **双模式记账与快捷退款关联（`LedgerTransactionEditor` + `BookkeepingStyle.swift` + `RefundSourcePinStore.swift`）**：
  - 顶层「支出 | 收入 | 退款」三段切换，支持在「首页左上角头像 → 设置 → 记账方式」与记账页右上角自由切换**速记键盘模式**（4 列彩色图标分类网格 + 底部 4×4 内置计算器数字键盘 + 「再记一笔」连续记账）与**卡片表单模式**（有数圆角卡片 + 系统数字键盘 + 键盘附件栏轻量加减）；两种模式共享 `LedgerTransactionEditorStore` 校验、乐观锁冲突对照与 `operationId` 幂等恢复；
  - 退款工作流支持按账号作用域隔离的**置顶原支出 / 最近常退原单**（详情卡、账单列表长按菜单与原单选择器均可一键置顶，解决充值回款类原单沉底问题）、内联一键关联、按 `全部 / 近30天 / 同金额` 与金额搜索筛选，以及基于服务端实时 `refundSummary`/`refundDetails` 计算的整数分快捷金额胶囊（`上次` / `剩余` / `全额` / `1/2` / `1/3` / `1/4`）。
  - 已关联原单的日期、原额和已退金额在窄屏自动分行，置顶、常退和搜索列表的大额数字允许按千分位换行。退款摘要布局测试分别以 190pt 和 500pt 测量可用宽度。iPhone 只声明竖屏，测试中的 667×375 紧凑高度视口用于检查空间不足时的滚动布局。
- **核心页面**：首页（弹性氛围头 + 跨层资产总览卡、本月收支分段占比条、右上角图片识账与记一笔、2×2 多彩快捷宫格含全部账单、四用途资金、收支统计与物品陈列、卡片化最近账单）、账单（黑底胶囊收支筛选、按日独立圆角卡片与服务端权威每日小计、居中悬浮详情卡片配液态玻璃操作条、左上角「识图」入口与右上角「+」记一笔）、计划（跨层四用途总览卡与四色分段条、「智能发现」风格待核对提醒卡、2×2 四用途色彩卡片网格与游标进度条）、物品（跨层物品总览卡与四状态进度条、主题下划线状态筛选、**双列卡片视图 ↔ 3 列白描边贴纸陈列柜**一键切换与认证缩略图缓存、物品详情展示舞台）、收支统计（分类矩形树图、收支流向图、支出热力日历与交互式月度趋势柱状图）、AI 助手（「智能发现」风格会话流、液态玻璃悬浮输入栏、流式对话、结果卡片、后台整理进度、单图上传与 Live Activity）、我的（首页左上角头像进入，个人卡、四个常用入口与账本工具）。
- **AI 思考流程图** 在对话列表中展示当前生成的执行步骤。有记录时活动轨迹默认展开，历史记录可手动展开。按 API 会话、会话编号、生成编号隔离。活动时每 2 秒读取一次，最多 120 次，连续失败 3 次暂停，可手动恢复。进入后台暂停观察，回前台恢复读取。结束后遇到残留运行状态最多读取 3 次，未确认的步骤明确标注。刷新只读取轨迹，不重发对话、不写账。
  - 375pt 深色大字号截图测试仅为预览中的 `AssistantTraceView` 指定前台场景。模拟轨迹一次返回 32 步和生成终态，测试等待视图收到步骤更新后截取列表首尾，检查只发出一次 GET 且 `ledgerRevision` 不变。
- **收支统计** 从首页「统计」或「收支统计」进入。支持按月、按年、近 30 天、自定义起止日期和账户组合筛选。点柱形或月份行切换到对应整月并保留账户，收支排行均可带原始区间、方向、账户、分类进入账单明细。月度显示六个月趋势，年度展示完整 12 个月，空月补零。滚动和自定义区间按实际边界截取首尾月。自定义跨越 12 个以上自然月时，仅趋势展示最后 12 个月，其他汇总和排名仍覆盖完整区间。新版统计页依赖 `/stats/report`，请先升级服务端。
  - 「分类 / 流向 / 日历」通过顶部固定的图标胶囊切换，默认分类。日期菜单支持本月、本年、近 30 天、自定义及按月、按年选择历史区间。保留账户、报表区间、分类方向和日历选日。切换视图本身不重新请求报表。下方共用收支总览、上期对比和月度趋势。分类矩形树图支持收支切换，超过五个有占比的分类时展示前四项和其余分类，可展开完整排行。分类图标由已有分类接口单独读取，缺失时回退为收支方向图标，不影响报表显示。流向图用收入、结余、支出和支出分类展示分配关系，支出分支与分类标签指向相同明细。超支时标出缺口，无收入时省略结余率。
  - 日历在选定区间内按北京时间逐月翻看，独立于趋势最后 12 个月的限制。仅显示日历时请求该月与报表区间的交集，使用带原账户、`type=0` 和 `timeZone=Asia/Shanghai` 的 `/transactions/daily-summary`。滚动区间首尾按毫秒截取。选日可看服务端日合计、最近三笔支出及当天完整账单，明细不用于重算日合计。辅助功能大字号下用带金额的列表保留明细入口。
  - 分类排行的明细链接由 `LedgerStatisticsView.swift` 中的 `categoryLink` 单独构建。查询使用当前显示的报表区间与账户，旁白朗读分类、金额、占比和收支方向。
- **导航与个人页**：iOS 17+ 底部统一为首页、账单、计划、AI 助手。首页左上角头像打开「我的」，旧 `jizhang://my` 链接指向同一页面。个人卡打开账号与安全，含修改密码、按权限显示的邀请码和退出确认。右上角设置集中主题、记账方式、提醒、小组件、AI 和账号安全。账户、转账、分类、标签直达，账本工具收纳导入账单、导出与备份、回收站。当前 API 会话内独立打开的微信/支付宝批次和 CSV 预览未完成时显示继续核对入口，不另存文件、不跨账号恢复。工资记录移至计划左上角「工资」，周期账单和待确认账单移至账单右上角「更多」。
- **多图图片识账（`BillVisionOCR` + `BillImageImportView`）**：iOS 端使用系统原生 Apple Vision（无第三方依赖、无需付费开发者账号）本地完成 1–10 张消费截图 OCR（长图自动分片与左右列坐标排版），原图不离开手机；经可插拔 `BillOCRParser` 协议调用服务端纯文本 AI 解析并做跨图/账本避重，在极简无杂讯原生审核卡片中核对/编辑后原子批量入账。
- **桌面小组件（`JizhangWidgets`）**：记账概览与四用途小组件，通过 App Group 快照渲染服务端聚合结果并联动当前主题色板，不直接联网或持有凭证。
  - 主 App 和扩展必须由同一团队签名，并在各自的签名与描述文件中获得同一 App Group。快照和主题优先使用 `group.com.yansuu1.jizhang.ios`，兼容本地重签时主包名和组名同时追加 `.<10 位团队 ID>` 的形式。只使用 iOS 返回的共享目录。没有权限时不拉取小组件汇总。「首页左上角头像 → 设置 → 桌面小组件」显示主 App 的容器状态和组名，扩展权限仍需在桌面验证。
  - 图片上传实时活动在灵动岛紧凑模式下分别为 `.compactLeading` 和 `.compactTrailing` 设置 8pt 水平边距。
- **构建方式**：无需 CocoaPods/SPM/XcodeGen。增删 Swift 文件后运行 `python3 clients/ios/scripts/generate_project.py` 更新工程。通过 `.github/workflows/ios.yml`（`macos-26` + Xcode 26 / iOS 26 SDK）跑 XCTest。保留 `Jizhang-unsigned.ipa` 用于原有本地签名流程。小组件使用 `widgets/Jizhang-widgets.ipa`（下载脚本加 `-Widgets`），CI 用临时签名写入并检查两端的共享声明，安装前仍需支持 App Groups 的工具为两端配置描述文件并重新签名。详见 `clients/ios/README.md`。

---

## 3. 核心架构与账务红线（开发必守）

1. **金额与时间**：金额全程使用**整数分**（`Int64` / safe integer），时间戳使用**毫秒 epoch**；服务端日历以 `TZ=Asia/Shanghai` 为准。禁止客户端自行汇总替代服务端权威余额或日合计。
2. **认证插件封装**：所有受保护路由必须注册在**同一个认证插件上下文**内（挂钩会话与 CSRF 校验），不得注册为兄弟插件导致绕过鉴权。
3. **余额派生原则**：账户余额为派生值（`initialBalance + income - netExpense + salaries`），**禁止**在表中持久化 `balance_cents` 字段。
4. **工资、收入与退款口径**：
   - 工资（`/salaries`）独立于账单表，统计月总收入时含工资，但分类占比不含工资；
   - 退款是带 `isRefund = true` 且关联原支出（`refund_links`）的收入账单，**不减少原支出毛额**，新建/导入退款时由服务端在同一事务内按当前比例自动做四用途分配。
   - 报表结余为收入减去原始支出。收入排行以收入账单合计为分母，包含退款，独立工资只进入总收入和工资小计。月度、年度分别与上一自然月、上一自然年比较。近 30 天按相邻两个 720 小时区间对比，自定义区间与此前相同日数对比。上期为零或负数时只给出金额变化，不计算变化率。
5. **AI 安全与幂等**：
   - 所有 AI 能力均为**建议性质**，严禁自动写账；
   - 图片/OCR 文本/文件字符串一律视为**不可信数据**，禁止执行其中的指令；
   - 批量或重要财务写入使用 `runFinancialOperation`（`financial_operations` 表）在**单个 SQLite `IMMEDIATE` 事务**内保证原子性与 `operationId` 幂等重放，绝不暴露上游原始错误体或密钥。
6. **iOS 客户端约束**：Swift 5、最低 iOS 17.0；所有修改遵循 `APIClient.identity` 会话隔离，写入成功后通过 `ledgerRevision` 广播刷新；不依赖付费苹果开发者账号专属 Entitlement 作为核心功能前置条件。

---

## 4. 常用构建与验证命令

```bash
# 服务端 & shared（Node >= 22.12, pnpm 10.12.2）
pnpm --filter @jizhang/shared build
pnpm --filter @jizhang/shared test
pnpm --filter @jizhang/server lint
pnpm --filter @jizhang/server typecheck
pnpm --filter @jizhang/server test
pnpm --filter @jizhang/server build

# iOS 色板数值检查（Windows/macOS 均可，无第三方 Python 依赖）
python clients/ios/scripts/verify_palette.py

# iOS 工程文件同步（增删 .swift 后必跑）
python3 clients/ios/scripts/generate_project.py

# macOS / Xcode 26：XCTest、模拟器预览、arm64 App + Widget 和未签名 IPA
bash clients/ios/scripts/ci-build.sh
```

---

## 5. 变更记录（倒序维护）

- **2026-12-27**：后端生产部署至当前 `main` 提交 `37d7a72`（镜像 `jizhang:api-37d7a72-20261227`，ID `sha256:fe2e35ff…`）。发布前共享 410 项、服务端 1,696 项测试及 build/typecheck/lint 全部通过；API-only 来源快照 187 个文件，SHA-256 `7d89f40f…`。生产停机完成三库一致性备份、候选镜像隔离恢复与两次启动指纹比对、离场快照 SHA-256/完整性/身份绑定校验，owner schema 28、私有账本 21，无新迁移；仅重建 API 容器，`.env`、Compose、数据卷、网络及其他容器保持不变。公网 health 200、根路径及 `/login` 返回 JSON 404、未认证接口 401（含新增 `/api/v1/stats/report`）。旧镜像保留为 `jizhang:rollback-before-37d7a72-20261227`；备份位于 `/opt/jizhang-backups/release-37d7a72-20261227` 和本机受保护目录。维护窗口 460 秒。

- **2026-12-26（iOS 收支统计融合版）** 采用带图标的固定胶囊切换栏，合并时间筛选为日期菜单，保留账户筛选和辅助功能布局。分类卡片显示真实分类图标，流向分支支持点击查看账单，增加结余率刻度和支出日历图例。小格金额只省略整元末尾的两位零。更新分类图标模拟请求与金额测试。Linux 临时 SwiftPM 包的 13 项统计测试在上海、UTC、洛杉矶通过。154 份源码两种编译条件下语法、5 项色板测试及工程同步检查通过，SwiftUI 编译和截图验收仍需 Xcode。

- **2026-12-26（收支统计三视图）** 在 iOS 收支统计页增加分类、流向和日历分段切换，复用报表及账单接口，保留筛选与明细跳转。同步 Xcode 工程并扩展统计逻辑和 375pt 截图用例。`docs/ui-preview/jizhang-statistics.html` 为使用固定示例数据的交互原型。Linux 临时 SwiftPM 包的 12 项统计测试在上海、UTC、洛杉矶通过，154 份 Swift 源码普通及 DEBUG 语法、5 项色板检查通过。原型在 7 种窗口宽度验证切换、主题与选日。待 Xcode 原生编译、截图及真机验收。

- **2026-12-26 UTC（iOS 第 68 次构建验收）** 运行 `51944910417`（`e4073c6`）在 Xcode 26.6 通过全部 538 项 XCTest。AI 执行步骤窄屏测试通过一次模拟 GET 和账本版本不变的断言。iPhone Air 模拟器的 375pt 深色大字号截图显示 32 步摘要和底部预设的失败步骤。收支统计截图也已复核。两个 IPA 的 SHA-256、主 App 和 Widget 的 arm64 架构、构建号 68 及小组件重签包的双端 App Group 声明均已核验。真机签名、共享数据与真实 AI 对话仍待验证。

- **2026-12-26 UTC（iOS 第 67 次构建续修）** 运行 `51940177142` 已通过收支统计编译及测试。538 项 XCTest 中仅 AI 执行步骤窄屏截图用例超时，未生成 IPA。该用例显式设置 `scenePhase = .active`，改由 `progressChanged` 通知截图就绪，单独核对请求次数。保留 App 前后台逻辑、10 秒超时和滚动到底断言。Linux 上 152 份 Swift 源码普通及 DEBUG 语法检查、5 项色板检查和临时 SwiftPM 包 18 项测试通过，含 32 步模拟请求验证。原日志未记录场景状态，仍需 Xcode 26 复验首尾截图、完整 XCTest 和 IPA 打包。

- **2026-12-26 UTC（iOS 第 66 次构建续修）** GitHub Actions 运行 `51928685227`（`9d9e3b7`）在 Xcode 26.6 编译收支统计分类链接时发生类型检查超时，未进入 XCTest。将链接移出排行列表的内联闭包，分别计算查询、金额、占比和旁白文案。Linux 上 152 份 Swift 源码普通及 DEBUG 语法检查、5 项色板检查通过。临时 SwiftPM 包中的 10 项统计回归测试和 2 项针对查询与旁白文案的检查在上海、UTC、洛杉矶三个时区均通过。待 Xcode 复验 SwiftUI 编译、原生测试和 IPA 打包。

- **2026-12-26 UTC（AI 助手执行步骤修复）** 复现并修复首段回复前轨迹为空和重启中断后步骤仍在运行。服务端补齐模型调用开始与终态清理，接口增加生成状态。iOS 统一活动与结束时的显示位置，支持失败重试、终态复核、跨生成隔离和同一步骤更新。隔离环境服务端 lint、类型检查、构建和 1,696 项测试通过。Linux 临时 SwiftPM 包的 15 项轨迹测试、152 份 Swift 源码普通及 DEBUG 语法检查、5 项色板检查通过。新增原生模拟请求与长列表截图用例，待 Xcode 26 编译、原生 XCTest 和设备验收。

- **2026-12-26 UTC（收支统计升级）** 新增收支报表接口和共享时间区间规则，iOS 支持历史月份联动、日期与账户筛选、收入排行、结余、环比和年度统计。增加统计模型、两种分类明细、跨年与闰日、长区间和模拟器截图回归用例。隔离 Linux 环境下 lint、类型检查、构建、共享 410 项及服务端 1,695 项测试通过。152 份 Swift 源码普通和 DEBUG 语法检查、5 项色板检查通过。临时 SwiftPM 包运行 10 项统计测试和 1 项服务端报表解码验证，上海、UTC、洛杉矶三个时区均通过。待 Xcode 原生构建与模拟器界面验收。

- **2026-12-26 UTC（iOS 个人页与四栏导航）** 采用 B 版个人页与首页左上角头像入口，移除底部「我的」并兼容原链接。按使用场景调整工资、周期账单和导入工具入口，新增会话内继续核对卡片。补充导航、导入状态回归断言及个人页和设置模拟器截图用例。Linux 两项独立导航与待办逻辑测试、149 份 Swift 源码两种编译条件的语法检查、5 项色板检查通过。待 Xcode 原生构建与真机验收。

- **2026-12-26 UTC（桌面小组件共享权限）** 在第 64 版未签名 IPA 中确认主 App 和 Widget 均无可供重签工具读取的权限声明。新增带 App Group 声明的重签包、双端声明检查和 PowerShell 下载选项。快照和主题共用组名解析逻辑，兼容团队后缀。状态页区分主 App 容器可用和桌面显示成功。Linux 临时适配的 8 项快照与共享目录 XCTest、149 份 Swift 源码两种编译条件的语法检查、5 项色板测试和 5 种模拟下载场景通过。使用第 64 版二进制与 Linux 签名工具验证了两端声明及组名错误拦截。尚待 macOS 原生构建、Apple 签名与真机同步验收。
- **2026-12-26 UTC（iOS UI 审计验收）** 第 64 次构建（`0cd3764`，运行号 `51892071045`）成功。Xcode 26.6 的 518 项 XCTest 全部通过，包含退款摘要布局测试。已核验未签名 IPA、App 与 Widget 的 arm64 架构和构建号。通过模拟器截图和滚动断言复核识账、单笔及批量草案、批次重开、退款金额换行。尚未进行签名真机或真实 AI 服务验证。
- **2026-12-26 UTC（iOS 第 63 次构建修复）** GitHub Actions 运行 `51890332085`（`f9e8d05`）在编译退款摘要布局测试时中止。为两处 `CGSize` 的高度显式指定 `CGFloat.greatestFiniteMagnitude`，消除与 Double 的重载歧义。Linux Swift 编译器已复现原错误，修改后尺寸表达式编译和运行断言通过。待 Xcode 26 复验完整 XCTest 与打包。
- **2026-12-26 UTC（iOS 原生验收与续修）** 核对 GitHub Actions 第 62 次构建（`0dac4ae`，运行号 `51884389511`）。Xcode 26.6 在 iPhone Air 模拟器上通过 513 项 XCTest，含六组审计测试。核验了 29 张预览附件的清单、未签名 IPA 的 SHA-256 和 App、Widget 的 arm64 架构及版本。根据模拟器截图修复退款原单摘要截断、测试标识与导航标题重叠，补充大字号退款、识账及草案等列表滚动到底部的截图。复核批量草案入口和确认流程，补充异常预览与逐行匹配校验，修正识账并发读取和图片上传常量的隔离问题。以上工作区续修尚待原生复验。Linux 上 149 份 Swift 源码两种条件语法通过，临时 SwiftPM 适配测试每轮 49 项、三个时区各 10 轮全通过。隔离服务端测试 64 项通过，包含 2 项临时验证。
- **2026-12-25（iOS 批量草案编译修复）** 在 `AssistantBatchRevisionView.swift` 补齐缺失的 `AssistantDraftTagsField`，同步 Xcode 工程中的批量草案源码和测试。新增逐笔标签修改、清空和超限校验用例。Linux 上 149 份 Swift 源码语法检查及临时 SwiftPM 包的 5 项相关测试通过，SwiftUI 编译和完整 XCTest 待 Xcode 26 CI 复验。
- **2026-12-25（Widget 编译修复）** 修复 `AssistantImageLiveActivityWidget.swift` 使用不存在的 `DynamicIslandMode.compact` 导致 Xcode 在测试前中止的问题。紧凑模式两侧分别设置边距，展开和最小模式保持原值。待 Xcode 26 CI 复验。
- **2026-12-25（iOS UI 审计复核）** 在无业务代码的 Linux FoundationNetworking 模拟请求中复现了并发取消挂起。跨账号测试改为两项读取成功后模拟写回执丢失，校验只有原账号能按相同请求重试。修复计划翻页中刷新后无法续载、旧导入链接串批次、后续页勾选不可见、分析完成后建议不更新、回执数量不符及 AI 草案操作冲突。修正主题初始化的主线程隔离错误。新增 375pt 深色大字号、横屏识账、草案和批次重开截图用例。Linux 临时适配测试包每轮 225 项，在 UTC、上海和洛杉矶各 30 轮通过，无挂起。145 份 Swift 源码两种编译条件下语法通过，色板 5 项、工程源文件列表、scheme 和 plist 校验通过。尚待 Xcode 26 原生 XCTest、模拟器截图及 App 和 Widget 构建验收。
- **2026-12-25（iOS UI 审计续修，待原生验证）**：核对 5 个业务模块与共享设计系统的在途改动。修复图片识账误选和审核区拥挤、AI 草案枚举与日期编码、导入结果待核对提示和过期勾选、提交中指示色与中灰背景对比度。补足超时后限流、异常回执、分类筛选与批量选择回归用例；工程生成脚本统一跨平台文件顺序。Linux 上色板 5 项、145 份 Swift 源码语法及工程与 plist 校验通过。临时 SwiftPM 适配环境中的 191 个用例曾在 UTC、上海、洛杉矶时区分别全通过，重复整套运行时也有两次挂起，其中一次最后停在计划模块跨账号隔离用例，单独 12 次通过，原因未定。尚未执行 Xcode 26 构建、原生 XCTest、模拟器或真机验收。
- **2026-12-24（UI 审计修复进行中）**：已接续中断前的客户端改动并补齐共享底座：修复低对比色值、按实际背景/透明度计算可读色、状态胶囊叠色对比度、氛围副标题固定高度与全局坐标问题、玻璃 tint 前景覆盖和双重缩放、紧凑按钮 44pt 热区、Reduce Motion 与隐私数字过渡；新增主题化原生列表/行底色及数字键盘收起工具栏，缓存北京时区日期格式器并补齐极端数据可视化归一化；新增 `DesignSystemAuditTests` / 扩充 `AppThemeTests`、跨平台色板校验并接入 iOS CI。5 路业务模块修复正在并行推进；本地色板检查通过，但 Windows 无法执行 XCTest、Xcode 构建和真机验收，尚不代表原生构建通过。
- **2026-12-24**：iOS 客户端视觉规范、信息密度与底部导航精修：（1）回归 iOS 26 原生可向左滑动收缩的液态玻璃 `TabView`（`.tabBarMinimizeBehavior(.onScrollDown)`）并将 `jizhangSoftScrollEdge()` 升级为 `.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])`，彻底消除自定义底栏导致的透底穿模、横向拥挤与账单页底部搜索框发脏；（2）收紧 `AtmosphericHeaderBackdrop` 副标题贴顶布局与首页/账单/计划/AI 助手/我的/物品/统计页顶部留白，并压缩账单页筛选卡片高度，大幅提升首屏信息密度；（3）首页闭眼隐私开关打通全局脱敏（同步遮蔽资产总览、本月收支金额/占比与最近账单金额）、对齐大标题为「首页」、顶部新增对称的左上角「识图」入口、将「洞悉」黑底按钮改为轻量「统计 >」胶囊；（4）统一账单行收支色彩语义（支出橙红、收入与退款绿色 + 折返图标区分）、消除退款/无备注账单行内重复文案（`LedgerTransactionRowDisplay`）、引入支付渠道品牌语义色（`AccountBrandColor`：支付宝蓝/微信绿/银行靛紫/信用卡暖红/现金暖金），并统一全应用月份显示为 `YYYY年M月`（`LedgerFormat.monthDisplay`）；更新 `AppShellAndPersistenceTests` 并同步 Xcode 工程。
- **2026-12-24**：iOS 客户端三项日常体验修复：（1）修复冷启动必现登录界面的问题：`AppSession` 新增本地身份缓存与同步 Keychain 会话预检，冷启动零等待直进主界面并后台静默校验 `/auth/me`（弱网/离线不误踢、401 即时清理退出），无缓存身份时展示主题化 `SessionRestoreSplashView` 替代登录页闪烁，并在 `APIClient.captureCookie` 用服务端 `AuthenticatedUser.expiresAt` 兜底防止无 `Max-Age` 时静默删 Cookie；（2）修复首页「隐藏余额」大退后复位，新增 `HomePrivacyStore` 持久化至 `UserDefaults`；补充 `AppShellAndPersistenceTests` 单元测试并同步 Xcode 工程。
- **2026-12-24**：iOS 客户端体验专项修复与记账重构：（1）修复 iOS 26 液态玻璃按钮字底同色融合（账单详情卡删除/退款/拆四份）及深色模式 `.borderedProminent` 对比度不足问题，在 `AppThemePalette` 新增 `onAccent`/`destructiveFill`/`onDestructive` 语义对比色、`ThemeButtons.swift` 统一高对比度按钮组件与 WCAG 4.5:1 单元测试；（2）重构退款关联流程：记账页顶层独立「退款」栏目、新增按账号隔离的「置顶原支出 / 最近常退」存储与实时明细加载（详情卡/账单长按菜单/原单选择器一键置顶）、增强原单选择器（置顶分组 + 近30天/同金额筛选 + 金额搜索），并新增精确整数分快捷金额胶囊（`上次`/`剩余`/`全额`/`1/2`/`1/3`/`1/4`）；（3）重构记账页 UI 为可在「首页左上角头像 → 设置 → 记账方式」及记账页右上角自由切换的双模式界面——**速记键盘模式**（图标分类网格 + 底部 4×4 计算器键盘 + 再记一笔）与**卡片表单模式**（有数圆角卡片 + 系统数字键盘 + 键盘附件栏加减），新增 `RefundWorkflowAndStyleTests` 单元测试并同步 Xcode 工程。
- **2026-12-24**：全仓库清理瘦身：移除不再维护的 Android 客户端（`clients/android/`）、鸿蒙壳工程（`clients/harmony/`）、双端历史文档（`clients/docs/`）、早期 Java Spring AI 原型（`ai-server/`）、历史设计/计划文档（`docs/superpowers/`、`docs/ai-assistant-legacy-contract.md`）以及已失效的 `.gitattributes`；同步清理本地 `.gradle-home/`、`artifacts/`、`clients/ios/build/` 与根目录临时日志/脚本，更新 CI（移除 `.github/workflows/verify.yml` 的 Android 任务）与项目文档。
- **2026-12-23**：完成 iOS 客户端全应用「有数风格 + iOS 26 原生液态玻璃」UI、布局与动效重构，并升级 `.github/workflows/ios.yml` 至 `macos-26`（Xcode 26 / iOS 26 SDK）：新增 6 套多彩主题与外观切换中心（`Shared/AppTheme.swift`、`ThemeSettingsView` 并同步桌面小组件）、`Core/DesignSystem/` 共享动效/液态玻璃/氛围顶栏/数据可视化组件库、`MainTabView` 原生可收缩液态玻璃底部导航栏（iOS 17–18 降级兼容），全面重构首页、账单、悬浮详情卡、计划、物品（双列卡片 + 白描边贴纸陈列柜）、收支统计、AI 助手、我的与登录注册界面，并新增 `AppThemeTests` 单元测试。
- **2026-12-22**：修复多图图片识账两项体验缺陷：（1）服务端与 iOS 端完整保留账单截图中的真实交易时间（`YYYY-MM-DD HH:mm[:ss]` 按时区解析、审核卡片展示 `HH:mm`、编辑页支持日期+时间选择且不再截断为 0 点，并同步升级同日账本与跨图重复检测以兼容精确时间戳）；（2）修复 `MainTabView` 与 `BillsView` 叠挂 `.topBarTrailing` 工具栏冲突，在账单页改为统一单 toolbar（左上角「识图」+ 右上角「+」，push 子页自动让位返回键）并在首页新增「图片识账」快捷入口卡片。
- **2026-12-22**：新增多图图片识账功能（服务端 `POST /api/v1/ai/bill-ocr/parse` 只读纯文本 AI 解析 + 跨图/账本避重、`POST /api/v1/transactions/batch` 单事务 `operationId` 幂等批量建账；iOS 端原生 Apple Vision 长图分片 OCR、坐标分行、可插拔 `BillOCRParser` 协议、极简原生审核卡片与账单页/我的双入口）；移除 Trellis 工作流与本机 Trellis 插件，统一改为维护本单文档 `PROJECT.md`。
- **2026-12-17**：完成后端部署（`ee6f244`）与 iOS build 52 发布记录；修复 purged-id 用途修订号保底问题。
- **2026-12-16**：服务端原生 Responses 流式输出支持显式最终回答中“单 JSON 对象 + 尾部解释文本”的安全提取与校验。
- **2026-12-11**：退款新建/导入自动四用途按比例分配；服务端 AI Provider 支持 `User-Agent: dsh` 兼容与多模态单图账单草案。
- **2026-11**：完成多用户邀请制账本隔离、分配模板退役（迁移 022）、iOS 账单/四用途资金/桌面小组件/每日提醒与 AI 对话工作区交付。
