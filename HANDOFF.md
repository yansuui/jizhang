# 1. 当前总目标与验收标准

解决用户在 Windows 用 Sideloadly 安装第 68 版 `widgets/Jizhang-widgets.ipa` 后「主 App 无法访问共享容器」的问题，以真机主 App 显示已连接、同步成功且桌面小组件显示当前账号的正确汇总为准。

# 2. 已完成改动清单

- 第 68 次构建修复已验收。当前新问题在真机签名安装后出现。用户确认使用的是小组件包和 Sideloadly。签名账号类型、桌面能否搜到扩展及最终描述文件的授权情况尚未确认。
- 在 `clients/ios/build/downloads/51944910417/` 放了两版 IPA、校验文件、构建信息和截图。`widgets/小组件安装说明.txt` 是为用户填写的 Windows 排查和 AltStore Classic 安装步骤，副本为 `/mnt/data/ios-68/widgets/widget-install.txt`。这些构建产物受 git 忽略。没有为此问题改动 App 源码或重新打包。
- 核对 `clients/ios/Jizhang/Features/My/LedgerWidgetStatusView.swift`、`clients/ios/Shared/LedgerWidgetSnapshot.swift` 的 `sharedGroup` 和 `resolveGroup`、`clients/ios/Jizhang/Core/LedgerWidgetSync.swift` 和 `clients/ios/JizhangWidgets/LedgerWidgetProvider.swift`。主 App 无容器时界面显示项目默认组名，同步在联网前就返回。
- 用户已将 AI 执行步骤和收支统计升级推送至 `9d9e3b7`。相关服务端、iOS 和测试文件清单见 `git diff --stat a039921 9d9e3b7`，功能和约束见 `PROJECT.md`，AI 验收计划见 `PLAN.md`。
- 第 66 次构建曾在 `clients/ios/Jizhang/Features/My/LedgerStatisticsView.swift` 的分类排行链接处编译超时。本会话已拆出 `categoryLink`，分开计算明细查询、金额、占比与旁白，更新 `PROJECT.md`。用户已推送 `e65df1665e45b854627036f9f7b327a384f0a3e3`。第 67 次已通过该处编译和统计测试。
- `e4073c6` 已推送至 `main`。`clients/ios/JizhangTests/ScreenPreviewTests.swift` 的 `testAssistantExecutionStepsAtCompactWidth` 仅为预览中的 `AssistantTraceView` 指定前台场景，通过 `progressChanged` 等待视图收到步骤，核对 GET 次数和 `ledgerRevision`。第 68 次通过后更新了 `PROJECT.md`、`PLAN.md` 和本交接记录。
- 本轮继续首页窄屏验收。`HomeView.quickActionColumnCount` 让独立预览在动态大字号且只有三个快捷入口时保持单行，四个入口仍使用两列。`BillImportAndPrivacyAuditTests` 增加列数回归断言。重新生成 `clients/ios/Jizhang.xcodeproj/project.pbxproj`，补登记 `LedgerAccountEditing.swift`、`LedgerAccountEditor.swift`、`LedgerTransferMutation.swift` 和 `LedgerAccountEditingTests.swift`，连续两次生成哈希一致。

# 3. 已运行验证与真实结果

- 第 67 次构建时，`git ls-remote --exit-code origin refs/heads/main` 与本地 HEAD 同为 `e65df16`。已核验 GitHub Actions 运行 `51940177142`、作业 `160588720358` 和诊断包 `ios-diagnostics-67`（附件 `17908688869`）。下载文件的 SHA-256 与 GitHub 一致，为 `c0ddabd9c80161ef753dc1e1c90ea17df34ac13bc3e278b335bd4b50629d7782`。
- 远端 `bash clients/ios/scripts/ci-build.sh` 使用 Xcode 26.6（17F113），538 个测试中 537 个通过，唯一失败的 `ScreenPreviewTests.testAssistantExecutionStepsAtCompactWidth` 产生两条错误，退出码 65，未生成 IPA。日志原文如下。

```text
ScreenPreviewTests.swift:517: Asynchronous wait failed: Exceeded timeout of 10 seconds, with unfulfilled expectations: "Execution steps received".
ScreenPreviewTests.swift:546: XCTUnwrap failed: expected non-nil value of type "UIScrollView" - Expected scrollable content in assistant-trace-large-dark
```

- 模拟器附件仅显示「正在等待 AI 回复…」。`AssistantTraceTests` 15 项、`AssistantWorkspaceTests` 23 项（含模拟轨迹 GET）、`PlanAssistantAuditTests` 41 项、`LedgerStatisticsTests` 7 项和收支统计截图测试均通过。上次统计修复在 Linux 用 `swiftc -frontend -parse -swift-version 5` 普通及 DEBUG 验证 152 份源码，临时 SwiftPM 包用 `swift test -j 2` 在上海、UTC、洛杉矶各 12 项通过，色板 5 项通过。上述结果来自修复前的构建。

- 第 68 次构建（`e4073c6`，运行 `51944910417`，作业 `160603575360`）执行 `bash clients/ios/scripts/ci-build.sh` 成功。Xcode 26.6 的 538 项测试全部通过，原失败用例耗时 2.029 秒。已核对 iPhone Air 模拟器的首尾截图，首屏显示 32 步，末行「账单 · 查询」显示预设的失败状态。
- 已按 GitHub 的摘要核验 `Jizhang-ios-68` 与 `ios-diagnostics-68`，两个 IPA 的 `sha256sum --check` 均通过。主 App 和 Widget 均为 arm64、构建号 68，小组件重签包两端均声明 `group.com.yansuu1.jizhang.ios`。日志中还有 OCR 弃用和 Swift 并发警告。

- 本次复核在 `clients/ios/build/downloads/51944910417/widgets/` 执行 `sha256sum -c SHA256SUMS.txt` 返回 `Jizhang-widgets.ipa: OK`。用 Python 的 zipfile、struct 和 plistlib 读取两个 Mach-O 签名的权限声明，均含 `group.com.yansuu1.jizhang.ios`，CI 包没有最终设备描述文件。无法据此推断 Sideloadly 重签后的实际权限。
- 依据 AltStore 官方源文件 `AltStore/Operations/FetchProvisioningProfilesOperation.swift` 的团队后缀规则核对两个包名。临时 SwiftPM 包在 Linux 用 `swift test -j 2` 运行 `clients/ios/JizhangTests/LedgerWidgetTests.swift` 中快照和共享组解析测试，8 项通过。使用注入目录，未验证 iOS 实际授权。
- 本轮在容器中运行 `python3 clients/ios/scripts/verify_palette.py`，5 项通过。`corepack pnpm --filter @jizhang/shared build` 与 `typecheck` 通过，首页静态断言、工程引用检查和相关文件 `git diff --check` 通过。共享 Vitest 因缺失 `@rollup/rollup-linux-x64-gnu` 可选二进制未启动。服务端 typecheck 因容器依赖链接不完整且 Fastify 插件类型版本不一致失败，不能归因于首页代码。容器没有 Xcode、Swift 或模拟器，因此没有运行原生 XCTest 或截图。

# 4. 未完成事项与下一步第一条指令

1. 在 macOS CI 或本地 Xcode 26.6 执行 `bash clients/ios/scripts/ci-build.sh`，重点运行 `ScreenPreviewTests.testHomeSimplifiedOverviewAt375PointsWithPrivacyAndLargeText` 和 `BillImportAndPrivacyAuditTests`，检查 375pt、动态大字号、深色、隐藏金额和三个快捷入口的截图。
2. 如果截图出现文字换行或入口间距问题，只做最小布局修复后重跑原生测试。保留现有空数据和隐私语义，不把金额隐藏扩大为隐藏分类、日期或入口。
3. 真机小组件问题仍按签名账号、扩展可见性和最终 App Group 授权排查。不要要求账号密码、私钥、验证码或完整描述文件，也不要把模拟测试当成真机验收。

# 5. 关键约束与已排雷结论

- 「项目默认 App Group」仅为预期值。第 68 版支持原组和主包名、组名同时追加 10 位团队 ID。iOS 必须实际授权主 App 和扩展访问相同容器。不要硬编码猜测组名、使用私有 API、向小组件写入登录凭证或在无容器时请求汇总。不要删除用户旧安装、代签、撤销证书、推送或部署。
- 第 67 次的日志没有记录实际场景状态，无法单独确认触发原因。旧测试的 `ready.fulfill()` 在模拟处理器内部且位于 JSON 序列化之前。10 秒内未到达该处，首屏一直等待，无法找到有足够内容的滚动区域是后续症状。测试传入的 `active: true` 代表生成活跃，与 SwiftUI 场景状态不同。后台会在第 285 行直接返回。不要删除后台保护、延长超时掩盖故障或跳过滚动断言。该测试不连接真实模型，不能据此判断线上服务故障。
- 轨迹只展示安全元数据，不暴露私有推理、参数、账单或密钥。重试只能读取元数据，不能重发模型请求、写账或更改 `ledgerRevision`。继续保持 API 身份、对话和生成隔离。
- 当前 Linux 没有 Xcode。GitHub 公共 API 曾限流，已通过公开 Actions 页面和校验过摘要的公开诊断包完成排查。工作区存在换行差异和本机 `.claude/settings.local.json`，使用 `git diff --ignore-cr-at-eol` 核对，避免批量暂存。上次试推送环境未配置 GitHub 写入凭据，用户自行推送成功。本次验收未推送或部署。

# 6. 首页信息层级与隐私显示决策（2026-12-27）

用户反馈当前首页展示数据过多，开启隐藏后大量内容不可读，导致首页出现无效信息。后续首页优化采用以下方向。

- **首页职责**：只承担账户状态、下一步操作和最近活动。四用途资金详情、完整收支统计、物品资产陈列和较长账单列表回到各自的专属页面。
- **首屏结构**：顶部保留头像、隐私开关、识图和记一笔。主体只保留一个总览卡，展示可用余额或资产总额、本月收入、本月支出、本月结余等 3–4 项关键指标。
- **快捷操作**：保留记一笔、识图、账单、计划四个紧凑入口，减少重复入口和说明卡片。支出、收入和退款继续在记账编辑器内切换，避免首页入口与实际编辑状态不一致。
- **条件展示**：待处理模块只在确实存在待核对、待确认或异常事项时出现。全为零、无数据或无待办的卡片不占用首页空间。
- **最近账单**：默认显示 3–5 条，保留分类、商户、日期、账户和操作入口，提供「查看全部」进入账单页。
- **隐私开关语义**：普通隐私开关限定为「隐藏金额」。金额以 `••••` 脱敏，分类、日期、商户、账户和入口继续可见。图表保留结构，隐藏具体金额与百分比。后续可另行评估更强的「隐私模式」，不在第一轮混入。
- **交互验收**：隐藏状态下首页仍可理解、可导航、可操作，不出现大面积空白或失效卡片。第一轮实现后先生成首页预览图，再根据预览调整密度和间距。

本轮已完成首页第一版收敛。修改 `clients/ios/Jizhang/Features/Home/HomeView.swift`，将首页压缩为一个总览卡、四个紧凑入口和最多五条最近账单。隐私开关只遮蔽金额，空的最近账单模块不占位。预览图与源文件分别为 `docs/ui-preview/home-simplified-preview.png` 和 `docs/ui-preview/home-simplified-preview.svg`。`PROJECT.md` 已同步记录。

下一步第一条指令是使用 Xcode 原生构建和模拟器预览检查首页在 375pt、动态字体和深色模式下的实际布局，再根据截图微调间距或文字换行。当前环境没有 Swift/Xcode，尚未完成原生编译、XCTest 和真实模拟器截图验收。
