# Jizhang 个人记账软件 · AI 执行步骤历史修复计划

本文保留 2026-12-26 的 AI 执行步骤专项计划及当时验证结果，服务于个人记账中的查询、预览和确认操作。当前功能范围与后续计划统一见 [PROJECT.md](PROJECT.md)，日常使用见 [USAGE.md](USAGE.md)；[HANDOFF.md](HANDOFF.md) 记录后续会话的开发交接。

历史进度（2026-12-26）：服务端和 iOS 修复已实现，第 68 次 Xcode 构建通过，真机与服务端联调仍需另行验收。

## 进展记录

- 修复前的两个失败用例分别返回空轨迹和重启后仍为 `running` 的工具步骤。修复后，流式与缓冲模式在首段回复前都能读取 `thinking`，中断时未完成的记录会关闭。
- 服务端全量 1,696 项通过。Linux 临时 SwiftPM 包运行 15 项轨迹测试，包含同 ID 状态更新、失败恢复、手动折叠、终态补读和旧响应隔离。
- 第 68 次构建在 Xcode 26.6 通过 538 项 XCTest。已核对 375pt 深色大字号下 32 步列表的首尾截图。下一步联调真实对话，检查输入栏、停止、断网恢复、重开历史和切换对话。

## 目标和优先级

用户确认的首要问题是 **步骤不显示、卡住或状态不更新**。先定位同一次生成在哪个环节失去进度，再按证据修复。范围包括生成中的提示、执行步骤和生成结束后的历史消息。保持现有视觉风格，暂不重做流程图样式。

### 验收标准

| 场景 | 通过条件 |
|---|---|
| 首次读取成功但没有步骤 | 生成中显示真实的等待状态。后续出现步骤时，在下一次成功读取后可见，无需退出对话。 |
| 同一步骤由运行变为成功或失败 | 即使步骤总数不变，状态和耗时也会更新。折叠时可看出当前进度，展开后能看到对应步骤。 |
| 首次读取失败、网络短暂中断或轮询达到上限 | 读取失败与成功返回空列表能区分。保留已有步骤并提供恢复读取的入口，不能无提示地永久停在“进行中”。 |
| 正常完成、主动停止、失败或中断 | 对话进入终态即停止活动轮询，核对最终轨迹。即使最终读取失败，也不把旧步骤显示成仍在执行，不把未知结果显示成成功。 |
| 切换会话、连续生成、回到前台、重开历史 | 迟到的旧响应不能覆盖新请求。同一生成最多显示一份轨迹，已结束的请求不继续轮询。 |
| 没有工具调用、历史无轨迹或没有最终正文 | 不虚构工具步骤。无正文时仍能看到实际终态及可用的失败信息。 |

## 第一阶段　复现并判断问题在哪一层

- [x] 读 `AssistantView.swift`、`AssistantTraceView.swift` 和服务端轨迹读写路径，确认活动视图和历史消息使用不同入口。
- [x] 在 Linux 隔离副本运行服务端轨迹服务和流式路由已有用例，11 + 71 项通过。此为修复前基线。
- [x] **第一条开发任务**　在 `clients/ios/JizhangTests/AssistantWorkspaceTests.swift` 复用模拟请求工具，为同一生成依次返回空列表、工具运行中、同一工具已完成、生成结果。使用短测试间隔，逐次断言步骤 ID、状态和读取次数。复现后保留能捕捉故障的回归用例。
- [x] 加入三个变体。第一种先失败三次再恢复。第二种在读取未返回时停止或切换生成。第三种先收到生成终态，稍后才能读到轨迹终态。分别覆盖流式回复和缓冲回复。
- [ ] 对同一测试请求记录生成状态、轨迹 GET 是否发出、HTTP 结果、步骤序号与状态、界面实际显示。只用合成数据，保留必要的测试标识和相对时间。

| 观察结果 | 优先检查 |
|---|---|
| 生成已执行工具，但服务端始终返回空列表或旧状态 | 核对服务端开始、结束、持久化及终态清理路径。纯等待期间可能没有轨迹。 |
| 服务端有更新，客户端不再发 GET 或读错生成 | 检查视图身份、任务重启、连续失败和读取次数上限。 |
| GET 已返回新状态，界面仍显示旧状态 | 检查状态发布、折叠摘要、消息归属和活动视图到历史视图的切换。 |

## 第二阶段　优先修复 iOS 的步骤显示与刷新

相关文件位于 `clients/ios/Jizhang/Features/Assistant/`。

- [x] 在 `AssistantTraceView.swift` 的 `AssistantTraceStore` 中区分初始加载、成功为空、已有步骤、读取失败和更新暂停。保留最后成功结果。重试只读取轨迹。
- [x] 对照 `AssistantStore.swift` 和 `AssistantModels.swift` 的生成状态，检查活动视图的 `@StateObject` 与 `.task(id: active)` 是否在生成 ID 变化时继续使用旧实例。按 `APIClient.identity`、会话 ID、生成 ID 隔离；取消旧任务并拒绝迟到响应。
- [x] 核对当前 2 秒间隔、连续失败 3 次和最多 120 次读取的退出路径。保持有界轮询。区分正常结束和暂时停更，必要时提供手动刷新或前台恢复，避免多个轮询任务同时运行。
- [x] 在 `AssistantView.swift` 核对生成中视图、消息列表等待提示和 `AssistantMessageBubble` 的交接。使用可靠的生成终态结束等待，核对最后一次轨迹读取。若有写入时差，仅做有界补读。无对应消息时保留可理解的终态。
- [ ] 让摘要反映当前工具和实际结果，手动折叠后普通刷新不强制反复展开。复用 `AssistantToolPresentation` 的安全标题。若展开后挤压消息区，调整滚动布局并验证输入栏、停止按钮可用。

## 第三阶段　有服务端证据时修复记录与终态

- [x] 核查 `packages/server/src/routes/assistant.ts` 中的 `GET /api/v1/assistant/conversations/:conversationId/generations/:generationId/trace`，保持原有归属校验和禁止缓存设置。
- [x] 在 `packages/server/src/services/assistant-generation-runner.ts` 对照 `assistant-trace-service.ts` 检查工具调用的 `begin`、`finish` 与异常退出。按真实执行结果记录，不能仅因为等待较久就假造运行步骤。
- [x] 在 `assistant-generation-service.ts` 核查取消、失败和重启恢复。若已确认有未关闭步骤，补终态清理用例，再修复遗漏路径。关闭必须幂等，保留已结束步骤的状态与耗时。若服务端结果已正确，记录证据并跳过服务端改动。

## 第四阶段　验证与交付

- [x] 服务端改动后运行共享构建、服务端类型检查及相关测试。以下命令在项目根目录、已安装 Linux 或 macOS 原生依赖的环境执行。

```bash
pnpm --filter @jizhang/shared build
pnpm --filter @jizhang/server typecheck
pnpm --filter @jizhang/server exec vitest run --maxWorkers=1 --minWorkers=1 --no-file-parallelism test/assistant-trace-service.test.ts test/assistant-stream-routes.test.ts
```

- [x] iOS 回归覆盖 `AssistantTraceTests`、`AssistantWorkspaceTests` 和 `PlanAssistantAuditTests`。验证同一步骤更新、失败恢复、轮询停止、迟到响应隔离、折叠状态和只读请求。增加 `ScreenPreviewTests` 场景，检查 375pt、深色大字号、长步骤列表。
- [x] 增删 Swift 文件后用 `python3 clients/ios/scripts/generate_project.py` 同步工程。在 macOS/Xcode 26 执行 `RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh`，检查 XCTest、模拟器截图及 IPA。Linux 语法检查单独记录。
- [ ] 补充切换对话的截图场景，真机联调输入栏、停止、断网恢复、前后台切换和历史重开。
- [x] 交付时说明已复现的触发条件、实际修复点、回归结果和未验收项。更新 `PROJECT.md` 功能说明与变更记录，同步交接状态。

**全程约束**　流程图只展示公开执行元数据，不展示模型私有推理、原始工具参数、旧版参数摘要、账单正文、密钥或原始错误体。刷新不得重新发起生成、调用工具、改变 `ledgerRevision` 或触发写账。保留用户确认流程和工作区已有统计改动。
