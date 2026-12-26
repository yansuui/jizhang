# 1. 当前总目标与验收标准

完成 iOS UI 审计，在 Xcode 26 上验证当前工作区的 App、Widget、完整 XCTest 和未签名 IPA，核对紧凑宽度、深色、大字号及短视口下的账单审核、退款关联、AI 草案与批次重开，确保写入仍需确认且会话隔离不变。

# 2. 已完成改动清单

截至 2026-12-26 UTC，当前基线为 `f9e8d05`（GitHub Actions 第 63 次构建）。本轮只改了 `clients/ios/JizhangTests/LedgerEditorAuditTests.swift` 的 `testRefundSummaryWrapsBesideUnlinkAtCompactWidth` 以及仓库根目录的 `PROJECT.md` 和 `HANDOFF.md`。两处 `CGSize` 高度均显式指定为 `CGFloat.greatestFiniteMagnitude`，保留 190pt、500pt 测量宽度、布局断言和截图。没有修改应用或服务端逻辑，未提交、推送或部署。

以下为已进入 `f9e8d05` 的上轮续修，路径以 `clients/ios/` 为根。第 62 次成功构建早于这些改动，第 63 次在测试目标编译时中止。

- `Jizhang/Features/Assistant/AssistantView.swift`、`AssistantActions.swift`、`AssistantWorkspaceModels.swift`、`AssistantStore.swift` 接通批量预览、调整、确认、取消和完成后的历史明细。`canRevise` 拦截损坏的批量预览，保留原操作冻结重试。`AssistantBatchDraft.swift` 的 `previewRows`、`requiresCompletion`、`init(arguments:preview:)` 核对普通收支、逐行字段、条数、金额上限和重复标记。`AssistantBatchPreview.swift`、`AssistantBatchRevisionView.swift` 处理不完整预览、重复提示和加载指示色。
- `Jizhang/Features/Bills/LedgerEditorSharedComponents.swift` 新增 `LedgerRefundSourceSummary`，窄屏下将已关联原单日期、原额、已退金额分行显示，调整大字号标题和快捷原单金额。`LedgerRefundSourcePicker.swift` 的原额、已退和剩余金额允许千分位换行。
- `Jizhang/Features/Bills/BillImageImportStore.swift` 的 `runParse` 让两个并行读取任务在主线程访问依赖。`BillImageImportView.swift` 的照片选择器只捕获当前数量。`Jizhang/Core/AssistantImageUploadStore.swift` 的 `maximumResponseBytes` 显式标为 nonisolated。`Shared/LedgerWidgetSnapshot.swift` 的月份校验消除尾随闭包歧义。
- `JizhangTests/AssistantBatchTests.swift` 和 `AssistantWorkspaceTests.swift` 覆盖异常预览、逐行一致性、补齐后疑似重复、确认一次及刷新一次。`JizhangTests/LedgerEditorAuditTests.swift` 新增退款摘要尺寸断言和截图。`JizhangTests/ScreenPreviewTests.swift` 的 `captureJizhangPreview` 为测试标识单独留位，按需滚动列表并断言到底后保留 `-bottom` 附件。批量确认截图载入模拟会话以验证确认按钮可用。`JizhangTests/BillImportAndPrivacyAuditTests.swift`、`MyAuditRegressionTests.swift` 也启用底部截图。仓库根目录 `PROJECT.md` 已同步。

# 3. 已运行验证与真实结果

- 第 63 次运行 `51890332085`（`f9e8d053d7130df6f7fef023b27033e7b6939e48`，Xcode 26.6）失败。下载 `ios-diagnostics-63` 并核验其 SHA-256 与 GitHub API 一致。`logs/tests.log` 仅有两处编译错误，位于 `LedgerEditorAuditTests.swift:562:72` 和 `:563:70`，均为 `error: ambiguous use of 'greatestFiniteMagnitude'`。编译器给出 CGFloat 与 Double 两个候选，随后 `Testing cancelled because the build failed.`。该轮没有 XCTest 执行结果或 IPA。
- 在 Linux 用 `swiftc -swift-version 5` 编译从测试中提取的两条 CGSize 表达式，修改前两处均复现原错误，修改后编译、运行及宽高断言通过。临时复现脚本为 `/tmp/ios-check-failure/probe.sh`。再次运行 `bash /tmp/jizhang-batch-swift/review/static.sh`，149 份 Swift 源码 Debug/Release 语法、5 项色板、工程引用及生成哈希、scheme、6 个 plist 和脚本检查通过。当前环境无 Xcode，尚未用原生 XCTest 复验本次修复。

### 前轮验证记录

- GitHub Actions 运行 `51884389511`（第 62 次，提交 `0dac4ae1b5a35fe78756d77d56c231537a5911bb`）已成功。经公共构建镜像下载，并与 GitHub API 发布的两个构建包 SHA-256 校验一致。Xcode 26.6 / iPhone Air，原生日志为 `Executed 513 tests, with 0 failures (0 unexpected)`，含全部六组审计测试，Release `** BUILD SUCCEEDED **`。独立核对 IPA 校验和、App 与 Widget 的 arm64 文件头、版本 62 和最低 iOS 17.0。该结果**不含 f9e8d05 的续修及本轮编译修复**。
- 本机 `clients/ios/build/downloads/51884389511/` 保留了已核验的未签名 IPA、校验文件、元数据、日志和按名称整理的 29 张原生截图。该目录被 Git 忽略，换机器可能不存在。核对第 60 和第 62 次构建的四张目标附件，借助本地 OCR 和像素检查发现测试标识挤到标题处，另在 `bill-refund-editor-compact-synthetic-fixture` 发现日期、原额、已退数字被截断。首屏截图无法证明底部控件可达。
- 当前 Linux 上执行 `bash clients/ios/scripts/ci-build.sh`，色板和工程生成成功后 Linux plutil 提示 `No files specified.`，另用 `plutil -lint --` 校验全部 6 个文件通过。`xcodebuild -version` 返回 `xcodebuild: command not found`。未在本地运行 SwiftUI 类型检查、模拟器或签名安装。没有触发远端 CI。
- 临时目录 `/tmp/jizhang-batch-swift/review` 中 `bash static.sh` 通过，包含 149 份 Swift 源码的 Swift 5 模式 Debug/Release 语法检查、5 项色板、工程再生成哈希、源文件引用、scheme、plist 和脚本语法检查。`bash stress.sh` 使用 Swift 6.0.3 临时 SwiftPM 包，UTC、Asia/Shanghai、America/Los_Angeles 各 10 轮，每轮 49 项零失败。该包替换了 Apple 专用依赖，仅覆盖选取的模型及状态机。新增异常预览用例修复前有 8 个断言失败，修复后全通过。严格并发补查仍有旧的 OCR 引擎和进度回调的 Swift 6 告警，项目仍为 Swift 5。
- `/tmp/jizhang-batch-server.dn7MYZ/packages/server` 中用 `TZ=Asia/Shanghai node_modules/.bin/vitest run --maxWorkers=1 --minWorkers=1 test/verification-ios.test.ts test/assistant-workspace-routes.test.ts test/assistant-business-tools.test.ts` 验证 64 项通过，含 2 项临时测试。Swift 测试读取隔离服务端生成的 100 笔与修订后 99 笔两份数据，核对字段、顺序与重复提示。临时脚本、工具链和测试数据未加入仓库。

# 4. 未完成事项与下一步第一条指令

1. 用包含两处 `CGFloat.greatestFiniteMagnitude` 修复的源码，在 macOS / Xcode 26 从仓库根目录执行 `bash clients/ios/scripts/ci-build.sh`，或核对用户推送修复后产生的新构建。先确认 `JizhangTests` 编译和 `testRefundSummaryWrapsBesideUnlinkAtCompactWidth` 通过，再核对完整 XCTest、App 与 Widget 的 arm64 构建及 IPA。重跑原提交 `f9e8d05` 不会包含修复。
2. 按 `clients/ios/build/artifacts/previews/manifest.json` 的 `suggestedHumanReadableName` 对应到 `exportedFileName`。核对 `bill-import-review-375-accessibility-dark`、`bill-import-review-landscape`、`assistant-revise-expense-375-large-dark`、`assistant-batch-review-375-large-dark`、`batch-reopen-375-large-dark` 及各自的 `-bottom` 图。核对标题、按钮、滚动位置及草案初选，再看 `refund-linked-source-375-accessibility-dark` 和 `bill-refund-editor-compact-synthetic-fixture` 的金额是否完整。
3. 按原生结果修正问题，更新 PROJECT.md，验收后可清理交接。未经用户指示不要自行提交、推送或部署。

# 5. 关键约束与已排雷结论

- `Jizhang/Info.plist` 仅声明竖屏。实际旋转 iPhone 不会打开横屏页面，667×375 测试通过固定视口和紧凑垂直尺寸类模拟。没有修改全应用方向支持。
- 金额保持整数分、日期为毫秒 epoch 与 Asia/Shanghai。汇总由服务端提供，工资和关联退款不得混入批量普通收支。批量草案由服务端 `packages/server/src/services/assistant-batch-create.ts` 规范化，调整只生成新预览，明确确认才写账。会话按 APIClient.identity 隔离，成功后刷新 ledgerRevision，未知结果保留原 operationId 或 clientRequestId。本轮未修改服务端。
- 跨平台工作区有执行位和 CRLF 噪音，查看实质改动用 `git -c core.filemode=false diff --ignore-cr-at-eol --stat`。不要全量还原、格式化、暂存或删除用户原有文件。旧交接中 Linux FoundationNetworking 并发取消导致的挂起已在历史测试中处理。
