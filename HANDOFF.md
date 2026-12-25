# 1. 当前总目标与验收标准

继续 iOS 全量 UI 审计，检查并修复共享组件、应用壳、首页和识账、记账与退款、计划与 AI、我的和导入、小组件的在途改动，验收以回归用例稳定通过、Xcode 26 能构建 App 和 Widget、紧凑宽度及大字号下核心流程可用、账务和会话隔离约束不变为准。

# 2. 已完成改动清单

本轮已解决接手时记录的 Linux 测试挂起，仍需在 macOS 上完成 Xcode 26 原生验收。仓库 main 基线 8b745af，保留原有未提交改动及 6 组新增审计测试。用户希望可并行的任务使用子代理，本轮已并行复核主题和应用壳、AI 草案及平台文件导入。未提交或推送。以下路径以 `clients/ios/` 为根。

- `Jizhang/Features/Plan/LedgerUnclassifiedBills.swift`、`Jizhang/Features/Plan/LedgerIncomeAllocation.swift` 的 reload 清理过时的 loadingMore，旧请求仍按 generation 丢弃。新增翻页中途刷新测试。跨账号测试让配置与来源读取均成功，模拟提交断网，核对外账号不能重试、原账号重放相同操作且只刷新一次。
- `Jizhang/Features/My/NativeDataModels.swift` 的 NativeWorkspaceSessions.batch 区分新建入口与实际批次。`Jizhang/Features/My/NativeBatchImportStore.swift` 的 adopt、loadRows、confirm、defaultCategoryTitle、recommendedAssignment 处理同版多页勾选、分析状态变化、文件换版、分类与行一起发布、异常回执。`Jizhang/Features/My/NativeBatchImportView.swift` 显示真实默认分类和可明确选择的 AI 建议，终态不显示文件操作，金额窄屏可换行。
- `Jizhang/Features/Assistant/AssistantStore.swift` 的 pendingActionID、canRevise、canAct、applyHistory 及 `Jizhang/Features/Assistant/AssistantView.swift` 的操作按钮区分调整、确认、取消和冻结重试。`Jizhang/Features/Assistant/AssistantWorkspaceModels.swift`、`Jizhang/Features/Assistant/AssistantDraftRevisionView.swift`、`Jizhang/Features/Assistant/AssistantActions.swift` 处理分类层级、图片缺日期、退款关联、金额和历史日期。
- `Shared/LedgerFormat.swift` 的 wrappingMoney 供 `Jizhang/Features/Plan/PlanView.swift`、`Jizhang/Features/Bills/BillImageImportView.swift` 和批次页复用。识账页添加仅 DEBUG 的预览初始化器。`Shared/AppTheme.swift`、`Jizhang/Core/DesignSystem/ThemeSettingsView.swift` 在主线程初始化器里选默认回调与主题，存储键和 `Jizhang/Core/AssistantImageUploadCoordinator.swift` 的 identifier 明确为 nonisolated 常量。
- `JizhangTests/PlanAssistantAuditTests.swift`、`JizhangTests/MyAuditRegressionTests.swift`、`JizhangTests/BillImportAndPrivacyAuditTests.swift`、`JizhangTests/ScreenPreviewTests.swift` 新增回归与截图。captureJizhangPreview 用子控制器固定视口尺寸，默认 375×812，横屏测试用 667×375 和紧凑垂直尺寸类。仓库根目录 `PROJECT.md` 已更新。

### 上一轮的改动

- `clients/ios/Jizhang/Features/Bills/BillImageImportStore.swift` 的 BillImportCandidate.isBulkSelectable、BillImageImportStore.toggleBulkSelection、updateCandidate 统一批量勾选与编辑补全规则，疑似退款和重复项须逐笔勾选，不覆盖原有人工选择。
- `clients/ios/Jizhang/Features/Bills/BillImageImportView.swift` 的 reviewView、selectAllButton、candidateRow、statusNoticeRow、commitButton、BillCandidateEditSheet.save 处理大字号和横屏滚动、逐笔审核说明、辅助功能和加载指示色。
- `clients/ios/Shared/AppTheme.swift` 的 AppThemePalette.contrastingInk、readableTint、busyIndicatorTint 增加中灰背景黑白端点和忙碌指示色。`clients/ios/Jizhang/App/LoginView.swift` 的 AuthenticationAppearance.spinnerTint 与 `clients/ios/Jizhang/Features/Bills/LedgerCardFormTransactionEditor.swift` 的保存按钮共用指示色。
- `clients/ios/Jizhang/Features/Assistant/AssistantWorkspaceModels.swift` 的 AssistantDraftEditing.transactionType、fieldText、arguments 兼容 0/1 和 expense/income，枚举严格匹配，保留可空项及整数日期。`clients/ios/Jizhang/Features/Assistant/AssistantActions.swift` 的 AssistantPreviewFormat.scalar 显示本地化收支类型。`clients/ios/Jizhang/Features/Assistant/AssistantDraftRevisionView.swift` 修复 Picker 初选、原请求重试与北京日期选择。transaction.create 与 transfer.create 服务端按日期归零，编辑器仅选日期。
- `clients/ios/Jizhang/Features/Assistant/AssistantStore.swift` 的发送、workspaceMutation、确认及附件失败路径，`clients/ios/Jizhang/Features/Assistant/AssistantWorkspaceModels.swift` 的 AssistantSelectionStore.answer，`clients/ios/Jizhang/Core/AssistantImageUploadCoordinator.swift` 的上传失败路径均复用已有 APIError.isDefinitiveWriteRejection，408/429 不释放原请求。
- `clients/ios/Jizhang/Features/My/NativeBatchImportStore.swift` 的 adopt、resetRows、canConfirm、confirm、startNew、retryMutation 防止切换版本后沿用旧勾选，异常写入回执不作成功，保留未知结果的冻结内容。`clients/ios/Jizhang/Features/My/NativeBatchImportView.swift` 重开先读状态再轮询，`clients/ios/Jizhang/Features/My/NativeCSVImportView.swift` 与批次页区分导入前预览和结果待核对。`clients/ios/Jizhang/Features/Plan/PlanEditingStore.swift` 的 PlanReviewStore.id 改为初始化时固定的 nonisolated let，消除 Identifiable 隔离警告。
- `clients/ios/JizhangTests/BillImportAndPrivacyAuditTests.swift` 增加批量勾选、补全和人工覆盖测试。`clients/ios/JizhangTests/DesignSystemAuditTests.swift` 增加 256 级灰度测试。`clients/ios/JizhangTests/PlanAssistantAuditTests.swift` 增加枚举映射和超时后限流测试。`clients/ios/JizhangTests/MyAuditRegressionTests.swift` 增加负数回执和版本变化后刷新失败测试。
- `clients/ios/scripts/generate_project.py` 的 source_objects 按路径组成部分 casefold 排序，避免 Windows 与 Linux/macOS 生成顺序不同。重生成 `clients/ios/Jizhang.xcodeproj/project.pbxproj` 和 `clients/ios/Jizhang.xcodeproj/xcshareddata/xcschemes/Jizhang.xcscheme`，与本次开始前内容一致（忽略 CRLF）。`PROJECT.md` 已同步功能和变更记录。

# 3. 已运行验证与真实结果

- Linux Swift 6.0.3、Swift 5 模式。临时包在 `/tmp/jizhang-audit/TestsPortable`，跨机器可能不存在。先设置 `export PATH=/tmp/jizhang-audit/swift/usr/bin:$PATH`。在该临时目录执行 `bash followup/rebuild.sh final-build` 和 `bash followup/stress.sh final 90`。脚本使用 SwiftPM、FoundationNetworking 和替代的观察及颜色类型，选择性提取应用状态机和测试，部分截图用例仅检查输入，未渲染界面。最后 90 轮每轮 `Executed 225 tests, with 0 failures (0 unexpected)`，UTC、Asia/Shanghai、America/Los_Angeles 各 30 轮。保留 Linux XCTestCase 非 Sendable 跨隔离警告。先前 ThemeStore 的 `call to main actor-isolated static method 'defaultWidgetReload()' in a synchronous nonisolated context` 已修复。
- 旧用例可重复挂起，日志显示 bill-purposes 先失败，config 模拟响应尚未完成。无项目代码的 `followup/MockProbe.swift` 三轮均超时（124），改为先等待成功请求的对照三轮各 500 次通过。未改生产端并发结构。翻页中刷新前两列表都无法续载，批次旧链接、后续页勾选与数量错配也都先用断言复现后修复。
- `bash followup/static.sh` 通过。145 份 Swift 源码 Debug/Release 条件语法检查、5 项色板、App 104 / Widget 12 / XCTest 36 个编译源、scheme、6 个 plist 类文件及 `bash -n scripts/ci-build.sh` 全通过。工程再生成前后哈希未变。无 xcodebuild，未执行原生 XCTest、SwiftUI 类型检查、截图、IPA 或远端 CI。

### 上一轮验证（挂起问题已有上述后续结论）

- 在 Linux 临时目录 `/tmp/jizhang-audit` 解包 Swift 6.0.3，未向仓库添加依赖。`export PATH=/tmp/jizhang-audit/swift/usr/bin:$PATH` 后在 clients/ios 运行 `swiftc -frontend -parse -swift-version 5 -target arm64-apple-ios17.0 $(find Jizhang Shared JizhangTests JizhangWidgets -name '*.swift' | sort)`，145 个文件语法通过。这不检查 SwiftUI 类型。
- `python3 clients/ios/scripts/verify_palette.py` 5/5 通过。`python3 clients/ios/scripts/generate_project.py` 连续生成哈希相同，104 个 App 编译源、12 个 Widget 编译源、36 个测试源均按目标核对（共享源 7 个）。在 clients/ios 运行 `plutil -lint -- Jizhang.xcodeproj/project.pbxproj Jizhang/Info.plist Jizhang/Jizhang.entitlements Jizhang/PrivacyInfo.xcprivacy JizhangWidgets/Info.plist JizhangWidgets/JizhangWidgets.entitlements` 全部 OK。scheme XML 解析、`bash -n scripts/ci-build.sh` 和忽略工作区换行/执行位噪音的 diff --check 通过。
- 临时 `/tmp/jizhang-audit/TestsPortable` 下执行 `python3 prepare.py && swift test --jobs 4`。该脚本从工作区提取模型、状态机和部分 XCTest，适配 FoundationNetworking、替换 Apple 专用颜色/观察类型、跳过不能移植的 UI 等路径。它仅为本地补充验证，未加入仓库，跨环境可能不存在。修复前复现 OCR 全选、草案枚举及日期、异常回执、批次变动、429 冻结断言失败，修复后 `Executed 191 tests, with 0 failures (0 unexpected)`。UTC、Asia/Shanghai、America/Los_Angeles 各有成功整轮记录。
- 重复验证有两次未结束。一次 UTC swift test --skip-build 运行超过 90 秒，主动终止该临时进程，输出缓冲，最后用例无法确定。再次 `TZ=UTC timeout --kill-after=1s 12s stdbuf -oL .build/debug/JizhangPackageTests.xctest` 出现 `status 124`，末行 `Test Case 'PlanAssistantAuditTests.testSecondaryPlanningStoresRefuseCrossAccountReadsAndWrites' started at 2026-12-25 13:28:36.251`。单独运行该用例连续 12 次通过。日志在临时目录 latest.log、verify-UTC.log、check-*.log。未证明与原生环境或某一业务函数有关。
- 当前 Linux 环境没有 xcodebuild，未执行原生 XCTest、Xcode 编译、模拟器截图或 IPA 打包。未触发远端 CI。

# 4. 未完成事项与下一步第一条指令

1. 在有 Xcode 26 和 iPhone 模拟器的 macOS 仓库根目录运行 `bash clients/ios/scripts/ci-build.sh`。核对 SwiftUI 编译、六组审计测试、原生 XCTest、App 和 Widget 的 arm64 构建以及未签名 IPA。当前 Linux 机器无法完成这一步。
2. 检查 `clients/ios/build/artifacts/previews` 中的 bill-import-review-375-accessibility-dark、bill-import-review-landscape、assistant-revise-expense-375-large-dark 和 batch-reopen-375-large-dark。在模拟器实际旋转设备并滚动到底确认控件可达，再验证退款关联、草案初选、批次重开、深色与大字号。
3. 按原生结果修复问题，更新 PROJECT.md，验收后清理交接。不要自行推送或部署。

# 5. 关键约束与已排雷结论

- 金额用整数分，日期毫秒 epoch 与 Asia/Shanghai。服务端权威汇总，工资独立，关联退款不可自动改成普通收入。AI 只出预览，未获用户确认不写账。会话按 APIClient.identity 隔离，成功后刷新 ledgerRevision，未知结果按冻结的 operationId 或 clientRequestId 重试。本次未修改服务端。
- 上游 `packages/server/src/services/assistant-tool-registry.ts` 中 preparedTransaction 将 expense/income 归一为 0/1，dateArg 接受数字毫秒或 YYYY-MM-DD。禁止把毫秒当作字符串发送。主项目仍为 Swift 5、iOS 17+。
- 原工作区跨 Windows/Linux，git status 有大量权限位和 CRLF 噪音，使用 `git -c core.filemode=false diff --ignore-cr-at-eol --stat`，勿全量还原、格式化或暂存。保留原先未跟踪的 ThemedSurfaces.swift、6 个 *Audit*Tests.swift、verify_palette.py 及用户的其他文件。工程文件重排差异已消除。临时 SwiftPM 不等于 iOS 实机验收。
