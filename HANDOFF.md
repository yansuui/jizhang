# 1. 当前总目标与验收标准

修复用户确认的 iOS AI 助手「思考流程图」步骤不显示、卡住或状态不更新问题，确保生成时进度可见、终态不再显示运行中、切换对话不串记录、重试不重发模型请求。

代码和 Linux 验证已完成，待 Xcode 原生与真机验收。详见 [PLAN.md](PLAN.md)。

# 2. 已完成改动清单

- `packages/server/src/services/assistant-generation-runner.ts` 在流式和缓冲模型调用前后记录实际处理耗时，修复受限工具提前退出时漏关步骤。`assistant-generation-service.ts` 的 `persistTurn` 在失败、停止和中断事务内关闭未完成记录。`assistant-trace-service.ts` 的 `list` 为同毫秒的步骤增加稳定排序。`packages/server/src/routes/assistant.ts` 的轨迹 GET 增加 `generationStatus`，保留归属校验。
- `clients/ios/Jizhang/Features/Assistant/AssistantView.swift` 在聊天列表中保留当前生成的单份轨迹，覆盖无正文和结束后的状态。历史消息只在该生成最后一条助手消息上显示。`AssistantTraceView.swift` 更新 `AssistantTraceStore.observe`、折叠状态和摘要，增加有界补读、暂停提示、恢复入口、前后台处理及旧响应隔离。
- `packages/server/test/assistant-stream-routes.test.ts` 增加首段回复前、工具顺序、取消、归档与重启恢复断言。`clients/ios/JizhangTests/AssistantTraceTests.swift` 覆盖状态、恢复和迟到响应。`AssistantWorkspaceTests.swift` 增加只读轨迹请求测试。`ScreenPreviewTests.swift` 增加 32 步深色大字截图。更新 `PROJECT.md`、`PLAN.md`、`HANDOFF.md`。AI 修复未提交、未推送、未部署。
- 上一项收支统计功能已经实现在工作区，尚未提交或部署。请保留 `packages/shared/src/stats-window.ts`、`packages/server/src/routes/stats.ts`、`packages/server/src/services/{stats-service,salary-service}.ts`、两包的统计测试，以及 `clients/ios/Jizhang/Features/Home/LedgerModels.swift`、`clients/ios/Jizhang/Features/My/LedgerStatistics{View,Models,Filters}.swift`、`clients/ios/JizhangTests/{LedgerStatisticsTests,MyAuditRegressionTests,ScreenPreviewTests}.swift`、Xcode 工程和 `PROJECT.md`。其中筛选器、统计模型和统计测试为未跟踪的新文件。新版统计页依赖 `GET /api/v1/stats/report`。
- 当前本地基线 `main` 为 `a039921`，已包含 B 版个人页、首页头像、四栏导航和小组件共享权限改动。小组件按此前约定留到下次签名安装时验证，重点核对主 App 与扩展最终签名的 App Group 及桌面同步。

# 3. 已运行验证与真实结果

- 修复前在隔离副本用 Vitest 运行 `test/assistant-stream-routes.test.ts -t 'live execution trace|recovers unfinished'`，两项失败。错误摘要为 `expected [] to match object [ { kind: 'thinking', …(2) } ]` 和 `"status": "running"`（期望 `failed`）。修复后两项通过。
- Linux 隔离环境下 `pnpm --filter @jizhang/server typecheck`、`lint`、`build` 均通过。在服务端包目录执行 `TZ=Asia/Shanghai GOMAXPROCS=2 RAYON_NUM_THREADS=2 ./node_modules/.bin/vitest run --maxWorkers=1 --minWorkers=1 --no-file-parallelism`，81 个文件 1,696 项全通过。
- `swift test -j 2` 在 Linux 临时包运行 15 项轨迹测试全通过。该包提取实际轨迹数据和观察逻辑，去掉 SwiftUI、Combine 属性包装及依赖 APIClient 的构造器，使用模拟数据读取闭包。152 份 Swift 源码 `swiftc -frontend -parse -swift-version 5` 加与不加 `-D DEBUG` 均通过。色板 5 项通过。未运行原生网络模拟、SwiftUI 截图或真实 AI 服务。
- 上一项统计改动在隔离副本执行 `pnpm lint`、`pnpm typecheck`、`pnpm build` 均通过。共享 410 项、服务端 1,695 项全量测试通过。初次隔离副本漏拷 `docs/migrations/022-template-to-tag.sql` 导致 ENOENT，复制仓库原文件后复跑通过。
- `python3 clients/ios/scripts/generate_project.py` 重复生成一致，152 份 Swift 源码普通及 DEBUG 语法检查、5 项色板检查通过。临时 SwiftPM 包的 10 项统计测试与 1 项真实服务端合成报表解码测试在上海、UTC、洛杉矶通过。未运行包含统计改动的 Xcode 构建，尚未进行本次 AI 界面的模拟器或真机验收。

# 4. 未完成事项与下一步第一条指令

1. 先读 `PROJECT.md` 和 `PLAN.md`，从第四阶段原生验收继续。具备 macOS/Xcode 26 时运行 `bash clients/ios/scripts/ci-build.sh`，检查轨迹和统计相关 XCTest、模拟器截图及编译结果。没有用户指示不推送。
2. 在装有新版服务端的测试环境验证流式和缓冲首段回复前、主动停止、断网恢复、快速切换对话和无正文失败。核对步骤归属、输入栏、滚动、手动折叠、只读重试和历史重开。若有故障，按测试结果续修。
3. 同步原生验收结果。统计页、小组件的待验收内容保留，避免把旧版 IPA 当作本次验证。

# 5. 关键约束与已排雷结论

- 流程图只展示可公开的执行状态、工具名称和耗时。不得要求模型提供私有推理，不展示原始参数、账单内容、提示词、密钥、上游错误正文或旧版 `argumentSummary`。没有记录时不得虚构节点。
- 轨迹读取只允许刷新元数据，不得重发模型请求、执行工具或自动写账。保持 `APIClient.identity`、`conversationID`、`generationID` 隔离。确认前不写账，轨迹不可改变 `ledgerRevision`。
- 当前环境 Linux 无 Xcode、SwiftUI 或 iOS SDK。工作区原有依赖含 Windows 链接，必要时在临时副本用固定版本 pnpm 安装，复制测试需要的 `docs/`。使用 `git diff --ignore-cr-at-eol` 核对历史换行差异，避免批量格式化、回滚其他工作或未经要求推送。
