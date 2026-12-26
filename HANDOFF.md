# 1. 当前总目标与验收标准

查明并消除 GitHub Actions 第 67 次 iOS 构建的 AI 助手窄屏截图测试失败，验收时应在 Xcode 26 看到模拟轨迹 GET、32 步深色大字列表的首尾截图、完整 XCTest 通过并成功打包 IPA，同时保留 App 的后台暂停和前台恢复行为。

# 2. 已完成改动清单

- 用户已将 AI 执行步骤和收支统计升级推送至 `9d9e3b7`。相关服务端、iOS 和测试文件清单见 `git diff --stat a039921 9d9e3b7`，功能和约束见 `PROJECT.md`，AI 验收计划见 `PLAN.md`。
- 第 66 次构建曾在 `clients/ios/Jizhang/Features/My/LedgerStatisticsView.swift` 的分类排行链接处编译超时。本会话已拆出 `categoryLink`，分开计算明细查询、金额、占比与旁白，更新 `PROJECT.md`。用户已推送 `e65df1665e45b854627036f9f7b327a384f0a3e3`。第 67 次已通过该处编译和统计测试。
- 最新用户要求为「检查远程构建失败原因」。已完成诊断，尚未更改第 67 次涉及的测试或 App 代码。除本交接文档外没有新增仓库修改。已从第 67 次的 xcresult 提取 `/mnt/data/ios-67-assistant-trace.png` 和 `/mnt/data/ios-67-diagnostics.txt`，临时文件可能不跨会话保留。

# 3. 已运行验证与真实结果

- `git ls-remote --exit-code origin refs/heads/main` 与本地 HEAD 同为 `e65df16`。已核验 GitHub Actions 运行 `51940177142`、作业 `160588720358` 和诊断包 `ios-diagnostics-67`（附件 `17908688869`）。下载文件的 SHA-256 与 GitHub 一致，为 `c0ddabd9c80161ef753dc1e1c90ea17df34ac13bc3e278b335bd4b50629d7782`。
- 远端 `bash clients/ios/scripts/ci-build.sh` 使用 Xcode 26.6（17F113），538 个测试中 537 个通过，唯一失败的 `ScreenPreviewTests.testAssistantExecutionStepsAtCompactWidth` 产生两条错误，退出码 65，未生成 IPA。日志原文如下。

```text
ScreenPreviewTests.swift:517: Asynchronous wait failed: Exceeded timeout of 10 seconds, with unfulfilled expectations: "Execution steps received".
ScreenPreviewTests.swift:546: XCTUnwrap failed: expected non-nil value of type "UIScrollView" - Expected scrollable content in assistant-trace-large-dark
```

- 模拟器附件仅显示「正在等待 AI 回复…」。`AssistantTraceTests` 15 项、`AssistantWorkspaceTests` 23 项（含模拟轨迹 GET）、`PlanAssistantAuditTests` 41 项、`LedgerStatisticsTests` 7 项和收支统计截图测试均通过。上次统计修复在 Linux 用 `swiftc -frontend -parse -swift-version 5` 普通及 DEBUG 验证 152 份源码，临时 SwiftPM 包用 `swift test -j 2` 在上海、UTC、洛杉矶各 12 项通过，色板 5 项通过。第 67 次尚未修复或复跑。

# 4. 未完成事项与下一步第一条指令

1. 若用户要求继续修复，先检查 `clients/ios/JizhangTests/ScreenPreviewTests.swift` 第 10–41 行及 `captureJizhangPreview`，和 `clients/ios/Jizhang/Features/Assistant/AssistantTraceView.swift` 的 `TraceWatch`、`.task(id: watch)`。优先只在这个截图用例的 `AssistantTraceView` 上显式设置 `.environment(\.scenePhase, .active)`，保留真实模拟 GET、32 步响应和滚动到底断言。当前日志没有记录实际 scenePhase，后台判断是待验证的推断。
2. 在 Xcode 26 先单跑该用例，确认收到一次轨迹 GET 和两张截图。若仍失败，区分任务未启动、提前取消、URLProtocol 未拦截，检查 `clients/ios/JizhangTests/CoreAPIClientTests.swift` 中的 `CoreMockURLProtocol` 及 `clients/ios/Jizhang/Core/APIClient.swift`。随后运行完整 `bash clients/ios/scripts/ci-build.sh` 并核对 IPA。修复时同步更新 `PROJECT.md`。
3. 保留 `PLAN.md` 的真机与服务端联调事项，含停止、断网恢复、切换对话、历史重开。小组件仍待双端签名和真机共享验证。

# 5. 关键约束与已排雷结论

- `ready.fulfill()` 在模拟处理器内部且位于 JSON 序列化之前。10 秒内未到达该处，首屏一直等待，无法找到有足够内容的滚动区域是后续症状。测试传入的 `active: true` 代表生成活跃，与 SwiftUI 场景状态不同。后台会在第 285 行直接返回。不要删除后台保护、延长超时掩盖故障或跳过滚动断言。该测试不连接真实模型，不能据此判断线上服务故障。
- 轨迹只展示安全元数据，不暴露私有推理、参数、账单或密钥。重试只能读取元数据，不能重发模型请求、写账或更改 `ledgerRevision`。继续保持 API 身份、对话和生成隔离。
- 当前 Linux 没有 Xcode。GitHub 公共 API 曾限流，已通过公开 Actions 页面和校验过摘要的公开诊断包完成排查。工作区存在换行差异和本机 `.claude/settings.local.json`，使用 `git diff --ignore-cr-at-eol` 核对，避免批量暂存。上次试推送环境未配置 GitHub 写入凭据，用户自行推送成功。当前仅要求检查，不自行推送或部署。
