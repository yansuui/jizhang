# 1. 当前总目标与验收标准

产品定位：Jizhang 是个人记账软件，文档优先使用「个人收入记录」「日常收支记录」等生活用途说明；工资仅在来源判定、兼容接口及历史问题需要时具体说明。以下保留此前开发任务与待验收事项，当前功能总览见 PROJECT.md。

最新进度（2026-12-30 UTC）　P2-01 信用卡账单管理已完成 shared、服务端、iOS 代码与 Linux 回归。消费只记一次，部分还款走转账，退款归实际收款账户。先升级服务端，无迁移。未部署，原生验收待完成。

此前进度（2026-12-30 UTC）　P1-04 离线修改普通账单已完成服务端、iOS 和 Linux 回归。最近查看的普通账单可离线修改，草稿不写账，原单变动、删除或恢复后需重新核对。修改重试不能另建账单。未部署，原生验收待完成。

此前进度（2026-12-30 UTC）　P1-04 离线新建转账已完成服务端和 iOS 代码及 Linux 回归。未确认草稿不写账，确认后先保存，尚未发送可取消，结果未明只自动查回执。转出与转入账户各有版本保护。普通账单离线修改见最新进度。未部署，原生验收待完成。

此前进度（2026-12-30 UTC）　P1-07 常用记账模板已接入两套记账布局并通过 Linux 验证。套用后可编辑、撤销或取消，失效选项需重选，确认前不写账，连续录入不复用退款关联或操作编号。仍待 Xcode 和真机验收，未部署。

此前进度（2026-12-30 UTC）：按 PROJECT.md 仅 Linux 环境的下一步完成 P1-04 离线普通收支开发与 Linux 验证。验收要求草稿不写账、仅同步用户已确认的内容、重启后回执可核对、最多入账一次、服务器和用户隔离、余额仍以服务端为准。后续已接入转账新建和普通账单修改，原生验收仍待完成，未部署。

此前任务（2026-12-29）：在主会话中修复工资历史混入普通收入/退款，以及「记一笔」的工资分类不显示；要求来源可追溯、退款优先、收入只计一次、更正不改变到账金额和已确认比例，重试不重复、跨账号隔离。代码与 Linux 验证已完成，待 Xcode 原生验收，未部署。

在主会话顺序实现 PROJECT.md 的 P1-03、P1-05、P1-06 和 P1-08，并通过 Linux 回归；后续用 Xcode/iPhone 完成四项及原 P1-09 截屏识账的原生验收，余额可核对、确认前不写账、重试不重复、账号隔离。P1-04 普通收支已接入，详见上方最新进度。

# 2. 已完成改动清单

P2-01 信用卡账单管理（2026-12-30 UTC）
- packages/shared/src/credit-card.ts 与 index.ts 新增并导出 computeCreditCard。packages/shared/test/credit-card.test.ts 覆盖跨月、月末、闰年、部分还款、逾期、未来记录、期初和金额边界。
- packages/server/src/services/credit-card-service.ts、packages/server/src/routes/master-data.ts 新增 CreditCardService.list/save、GET /accounts/credit-cards 与 PUT /accounts/:id/credit-card，沿用租户与账户版本。packages/server/test/credit-cards.test.ts、packages/server/test/multiuser-isolation.test.ts 验证到账、汇总、恢复、冲突、认证及隔离。
- clients/ios/Jizhang/Features/My/LedgerCreditCard.swift 和 LedgerCreditCardView.swift 新增响应校验、账期设置与提醒及账单详情。MyView.swift 接入账户页提醒和信用卡入口，LedgerTransferEditor.swift 的 LedgerCardRepayment 绑定当前会话与转入账户。
- clients/ios/JizhangTests/LedgerCreditCardTests.swift、ScreenPreviewTests.swift 增加模型、写入与截图用例。同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/credit-card.html、USAGE.md、README.md、clients/ios/README.md、PROJECT.md 及本文件。

P1-04 离线修改普通账单（2026-12-30 UTC）
- packages/server/src/routes/transactions.ts 与 packages/server/src/services/transaction-service.ts 的 getForOfflineEdit、updateOffline、validateOfflineBill 增加 editOperationVersion=1、详情参数 offlineEdit=1 与 PATCH /offline/transactions/:id。校验原单、用途、账户和分类，回执先于版本校验，修改和实际恢复递增更新时间。packages/server/test/offline-bills.test.ts 与 packages/server/test/multiuser-isolation.test.ts 增加 16 项。
- clients/ios/Jizhang/Features/Home/LedgerModels.swift 与 Features/Bills/LedgerOfflineBills.swift 的 LedgerOfflineEdit、LedgerOfflineBill、LedgerOfflineBills 按账号保存最多 20 份最近查看的普通账单副本，冻结请求、校验重启数据和回执。Features/Bills/LedgerBillEditingModels.swift 的 loadEditSource、applySource 和保存路径接入冲突对照及重选。LedgerBillDetailCard.swift、LedgerOfflineBillsView.swift 与 LedgerTransactionEditor.swift 接入详情缓存、最近查看、修改状态、隐私与提示。
- clients/ios/JizhangTests/LedgerOfflineEditTests.swift 新增 11 项，ScreenPreviewTests.swift 增加 375pt 截图用例。同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/offline-bills.html、README.md、USAGE.md、clients/ios/README.md、PROJECT.md 和本文件。

P1-04 离线新建转账（2026-12-30 UTC）
- packages/server/src/routes/transactions.ts 的 /offline/bill-options 新增 transferOperationVersion=1。packages/server/src/routes/transfers.ts 和 services/transfer-service.ts 的 TransferService.createOffline 接入 POST /offline/transfers，沿用已登录会话、账户版本、runFinancialOperation 和原转账写入。packages/server/test/transfers.test.ts、multiuser-isolation.test.ts 增加 7 项测试。
- clients/ios/Jizhang/Features/My/LedgerOfflineTransfer.swift、LedgerTransferMutation.swift 新增本机转账记录、单条待办、原子保存、取消、回执与失败恢复。Features/Bills/LedgerOfflineBills.swift 和 App/JizhangApp.swift 共用当前账号的转账实例以及前台同步时机。
- Features/My/LedgerTransferEditor.swift、LedgerCatalogViews.swift、LedgerOfflineTransfersView.swift 和 Features/Bills/LedgerOfflineBillsView.swift 接入草稿、重选和隐私。Features/My/LedgerAccountEditing.swift 修复未修改的默认偏好被提交，避免不必要的账户版本变化。
- clients/ios/JizhangTests/LedgerOfflineTransferTests.swift、LedgerAccountEditingTests.swift、ScreenPreviewTests.swift 新增恢复、偏好及 375pt 截图用例。同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/offline-transfers.html、PROJECT.md、README.md、USAGE.md、clients/ios/README.md 和本交接文件。

P1-07（2026-12-30 UTC）
- clients/ios/Jizhang/Features/Bills/LedgerBillTemplate.swift 和 LedgerBillTemplatesView.swift 新增独立模板字段、校验、预填、列表、新建、更新、删除和隐私展示。
- 同目录 LedgerOfflineBills.swift 的 loadTemplates / changeTemplate 按服务器与稳定用户编号读写独立文件，复用受保护的原子写入。模板不进入同步队列。LedgerBillEditingModels.swift 的 saveTemplate / applyTemplate / undoTemplate 共用现有草稿、金额表达式和标签处理。重新读取时核对失效选项，修复旧服务端 409 后输入锁未解除。
- 同目录 LedgerTransactionEditor.swift、LedgerKeypadTransactionEditor.swift、LedgerCardFormTransactionEditor.swift 和 LedgerOfflineBillsView.swift 在两种布局接入 LedgerDraftActions 与统一弹窗。
- clients/ios/JizhangTests/LedgerOfflineBillsTests.swift 提取共用测试夹具，LedgerBillTemplateTests.swift 增加 11 项测试，ScreenPreviewTests.swift 增加模板截图用例。同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/bill-templates.html、PROJECT.md、USAGE.md、README.md、clients/ios/README.md 和本文件。

文档同步（2026-12-30）：更新 README.md、USAGE.md、PROJECT.md、PLAN.md、DEPLOY.md、HANDOFF.md、clients/README.md、clients/ios/README.md、docs/MULTIUSER.md、docs/migrations/022-template-to-tag.md、packages/cutout/README.md、packages/server/src/db/migrations/README.md、deploy/API-PRODUCTION-README.md、deploy/CUTOVER-KNOWN-SERVER.md、deploy/api-production-tools/README.md 和 RETENTION.md。明确个人记账定位，按当前实现同步功能、术语、备份与构建说明；此前开发和原生待验收状态保留。18 份 Markdown 的 84 个本地链接及 8 个章节锚点检查通过，556 个非 Markdown 文件与本轮开始快照一致；未重新运行应用构建或业务测试。

本轮 P1-04（2026-12-30 UTC）：
- packages/server/src/routes/transactions.ts、services/transaction-service.ts：新增 GET /api/v1/offline/bill-options 和 POST /api/v1/offline/transactions。TransactionService.createOffline 在现有 runFinancialOperation 事务中复用原记账逻辑，校验用户与引用版本。账单金额统一检查安全整数分。services/master-data-service.ts 的分类更新、排序和解除上级关系使用递增版本，保留原工作区 CRLF。
- packages/server/test/offline-bills.test.ts（10 项）和 multiuser-isolation.test.ts（新增 1 项）：重放、冲突、授权、边界、回滚与隔离。
- clients/ios/Jizhang/Core/APIClient.swift、App/AppSession.swift、App/JizhangApp.swift：按稳定用户编号激活 LedgerOfflineBills，登出或会话失效时停止，在前台联通时启动同步。
- clients/ios/Jizhang/Features/Bills/LedgerOfflineBills.swift、LedgerOfflineBillsView.swift：受保护的选项、草稿、已确认请求及回执状态，恢复时核对属主、编号及原字段。新建普通收支在兼容服务端上先保存再发送。仅待同步可以自动 POST，结果未明只查回执，显式重试也先查回执。
- 同目录 BillsView.swift、LedgerBillEditingModels.swift、LedgerTransactionEditor.swift、LedgerCardFormTransactionEditor.swift、LedgerKeypadTransactionEditor.swift：离线记账入口、两套编辑器、保存草稿和继续编辑、失效选项要求重选。Features/Home/LedgerModels.swift、clients/ios/Shared/LedgerPurpose.swift：可编码的草稿字段和分类版本。
- clients/ios/JizhangTests/LedgerOfflineBillsTests.swift（14 项）、ScreenPreviewTests.swift（新增 375pt 截图用例）、clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/offline-bills.html、PROJECT.md 与本交接文件。

本轮工资修复（2026-12-29，接在 P1-05 之后）：

- 根因证据：历史提交 a039921 的 clients/ios/Jizhang/Features/Plan/PlanEditorViews.swift 中 PlanIncomeEditor 以「新增收入分配」承接所有收入，却调用 /salaries；salary_records 没有分类和退款标记，无法从现存事实自动区别误记。现行个人收入记录页又只读该表，遗漏 transactions 内的工资分类。
- packages/server/src/services/salary-classification.ts：统一判定收入方向、非退款、内置工资 ID 或精确工资分类名。备注和比例分配不决定工资类型；保留已删除分类的历史归属。
- packages/server/src/services/ledger-entries.ts、stats-service.ts：工资历史合并两种来源；交易来源保留 transaction，kind=salary。退款优先，分类账单不复制为独立工资，收入统计只计一次。收入分类合计改从分类事实汇总，以免工资小计扩大后错误扣除工资分类。
- packages/server/src/services/salary-correction-service.ts、financial-fund-income-allocation.ts、routes/budget.ts：新增 POST /salaries/:id/correction，expectedSalary 快照与 operationId 单事务回执；替换来源并软删旧工资，保留金额、日期、账户和单笔冻结比例。历史合并分配、待核对分配及残缺来源拒绝猜测。无新迁移。
- clients/ios/Jizhang/Features/My/LedgerCatalogViews.swift、LedgerCatalogModels.swift：个人收入记录页改用可分页的统一工资筛选，隐藏金额；独立工资详情新增显式更正入口和事实快照。已更正后展示成功状态。
- clients/ios/Jizhang/Features/Bills/LedgerEntries.swift：接受 transaction/salary 来源并仍打开原账单。LedgerTransactionEditor.swift、LedgerBillEditingModels.swift、LedgerKeypadTransactionEditor.swift、LedgerCardFormTransactionEditor.swift：复用编辑器更正历史误记，锁定原金额/日期/账户、限制收入或退款、退款关联原支出、冻结请求、回执恢复、会话隔离及成功字段校验。记工资分类的提示同步说明会显示在工资记录。
- packages/server/test/salary-history-regression.test.ts（7 项）、ledger-entries.test.ts、stats.test.ts、multiuser-isolation.test.ts（新增 1 项）：分类、退款优先、余额与统计、冻结比例、回滚、幂等和隔离回归。只更新工资分类语义改变的旧断言，未删断言或跳过测试。
- clients/ios/JizhangTests/SalaryHistoryTests.swift（6 项）、clients/ios/Jizhang.xcodeproj/project.pbxproj、PROJECT.md：补模型、状态机、超时回执恢复和会话隔离测试，同步工程与文档。


本轮（2026-12-29，P1-05）：

- packages/shared/src/net-asset-history.ts、src/index.ts：新增并导出 computeNetAssetHistory / netAssetCents，BigInt 累计并校验整数分，按日期一次回放账单、工资、转账和对账调整；提前撤销未来生效的调整不产生短暂负向变动。
- packages/server/src/services/net-asset-history-service.ts、routes/master-data.ts：新增 GET /api/v1/accounts/net-asset-history，支持 months=1..60、endMonth、accountId；在既有认证与租户上下文、单次只读事务返回月末资产负债、区间变动、账户贡献和当前账面。
- packages/shared/test/net-asset-history.test.ts、packages/server/test/net-asset-history.test.ts、packages/server/test/multiuser-isolation.test.ts：10 项纯计算、23 项接口/服务和 1 项跨用户回归。
- clients/ios/Jizhang/Features/My/LedgerNetAssetHistory.swift、LedgerNetAssetHistoryView.swift、LedgerStatisticsView.swift：新增历史响应与校验、统计页入口、3/6/12/24/60 月、月份前后移动及账户筛选，API identity 隔离、ledgerRevision 刷新、404 提示与隐私隐藏曲线。
- clients/ios/JizhangTests/LedgerNetAssetHistoryTests.swift：5 项 Foundation 模型、月份、范围及异常响应测试。
- clients/ios/Jizhang.xcodeproj/project.pbxproj：重新生成并检查新增源码与测试入目标、重复生成一致。
- docs/ui-preview/net-asset-history.html：固定示例数据交互示意，含账户、区间、隐藏金额、深色和大字号；非原生截图。
- PROJECT.md：更新服务端/iOS 现状、P1-05、下一步与变更记录，P1-05 保持未勾选，等待原生验收。

此前已完成的 P1-03、P1-06、P1-08（保留）：

- packages/server/src/services/monthly-budget-service.ts：新增 MonthlyBudgetService.get/save。北京时间自然月、整数分、expectedRevision、末级分类限额、剩余/日建议/预测、发薪日及稳定提醒编号。设置保存在现有 settings，无迁移。预算取毛支出，退款不回补。
- packages/server/src/routes/budget.ts：在既有认证与租户上下文注册 GET/PUT /api/v1/budget/monthly，校验未知/重复/无效字段。
- packages/server/src/services/recurring-service.ts：修改前核验最终分类/方向/账户组合，安全整数金额和时间，频率或锚点变化才重建游标，无关编辑保留游标，重复启停无副作用。
- packages/server/test/monthly-budget.test.ts：预算验收公式、跨月退款、删除恢复、零预算超支、北京月界闰月、发薪日、CAS、提醒、输入、认证与 CSRF，以及周期引用/金额/游标回归。
- clients/ios/Jizhang/Features/Plan/MonthlyBudget.swift：响应模型、北京月份工具及按账号保存最近 200 条已读提醒。
- clients/ios/Jizhang/Features/Plan/MonthlyBudgetView.swift：共用 MonthlyBudgetSummary、预算详情与编辑，结果不明冻结表单，404 提醒升级，金额与比例遵守隐私。
- clients/ios/Jizhang/Features/Plan/PlanView.swift：接入预算入口，四用途资金及旧参考保留。
- clients/ios/Jizhang/Features/My/LedgerRecurringView.swift：LedgerRecurringDraft、规则与已处理列表、显式生成、确认/忽略和编辑器；生成不写实账。
- clients/ios/Jizhang/Features/My/MyView.swift、LedgerCatalogModels.swift：周期账单正式入口及 Frequency.CaseIterable。
- clients/ios/Jizhang/Features/Home/HomeQuickActions.swift、HomeQuickActionsSettings.swift：最多四项、排序、隐藏、重置；按服务器和稳定账号隔离，无编号不持久化。
- clients/ios/Jizhang/Features/Home/HomeView.swift、clients/ios/Jizhang/App/JizhangApp.swift：传入账号作用域，接入配置与预算摘要，快捷区显示的记账/识图不重复出现在顶栏。保留四栏导航、固定统计/物品入口及隐私。
- clients/ios/JizhangTests/HomeQuickActionsTests.swift、LedgerRecurringEditingTests.swift：8 项偏好/提醒/月份及周期编辑测试。
- clients/ios/Jizhang.xcodeproj/project.pbxproj：统一重新生成并核验一致。
- docs/ui-preview/p1-daily-tools.html：固定数据的三项交互示意，无原生截图。
- PROJECT.md：同步第 2 节、5.0、P1-03/P1-06/P1-08、下一步及变更记录。三项保留未勾选，等待原生验收。
- 前会话 P1-09 的 PaymentCaptureIntent、商户记忆、审核、付款时间解析及日历改动均保留，详见 PROJECT.md 的 P1-09 和 2026-12-29 记录。

# 3. 已运行验证与真实结果

P2-01 信用卡账单管理本轮验证
- bash /tmp/card/server.sh full 按原锁文件隔离安装。shared、server 的 build、typecheck、lint 通过，TZ=Asia/Shanghai 下全量 435 项和 1,824 项通过。首次新增接口测试 404，接入后通过。测试编写中首次 typecheck 出现尚未使用的测试辅助项，补齐测试后通过。SQLite 快照恢复、重复初始化、跨用户、同编号重试与收支口径已验证。
- bash /tmp/card/test.sh 以 Swift 6.2.3、Swift 5、targeted 并发检查、警告视为错误，131 项通过，含 6 项新增 Swift 测试及 1 项 Swift 经 URLProtocol 联调真实 Fastify 与内存 SQLite。还款成功响应丢失，仅 1 次 POST、1 次查回执、1 条转账、1 份回执。重建客户端后待还 30 元、未出账 20 元、卡余额 −50 元。临时适配 Combine、Keychain、CryptoKit 和网络，未验证 Apple SDK。
- bash /tmp/card/preview.sh 在 Chromium 的 320、375、430、820 宽度验证逾期、结清、隐私、深色大字号、提醒开关与横向溢出。bash /tmp/card/native.sh 通过 190 份 Swift 普通和 DEBUG 语法、重复工程生成、plist、色板 5 项、构建诊断 6 项。隔离运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，适配 Linux plutil 后停在 line 24: xcodebuild: command not found。未提交、推送或部署。

P1-04 离线修改普通账单本轮验证
- bash /tmp/billedit/check-server.sh full 按原锁文件隔离安装，shared、server 构建及 server typecheck、lint 通过。TZ=Asia/Shanghai 下 86 文件 1,814 项全量通过。最初 13 项定向测试缺少版本和能力标记。首次全量 transactions.test.ts:1032 的 toContainEqual(deletedBill) 失败，修复同毫秒删除时间兼容性后保留原断言通过。
- bash /tmp/billedit/test.sh 使用 Swift 6.2.3 临时适配包，Swift 5、targeted 并发检查、警告视为错误，128 项通过。含 4 项 Fastify 内存 SQLite 联调。13.50 元支出修改为 16.03 元，响应丢失并重启后 1 次 PATCH、1 次回执查询、1 笔账单、1 份回执、余额 −16.03 元。另一设备先改成 15 元时旧提交没有写回执，再确认后保留 15 元和本机备注。
- bash /tmp/billedit/preview.sh 通过 Chromium 320、375、430、820 宽度的草稿、取消、冲突、核对、隐私、深色大字号及横向溢出检查。bash /tmp/billedit/native.sh 通过 187 份 Swift 普通与 DEBUG 语法、工程重复生成、plist、色板 5 项、构建诊断 6 项。隔离运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，适配 Linux plutil 后停在 line 24: xcodebuild: command not found。临时包适配 Combine、Keychain、CryptoKit 和网络，未验证 SwiftUI 或 Apple SDK。未提交、推送或部署。

P1-04 离线新建转账本轮验证
- bash /tmp/p104/check-server.sh full 在相同锁文件隔离安装下，shared 构建、server build、typecheck、lint 及 TZ=Asia/Shanghai 全量测试通过，86 文件 1,798 项。先运行新增测试复现接口 404 和能力标记缺失，完成后 7 项全部通过。
- bash /tmp/p104/test.sh 使用 Linux Swift 6.2.3 临时适配包、Swift 5、targeted 并发检查及警告视为错误。115 项通过，含 13 项离线转账、12 项原转账、7 项账户和两项 Swift 经 URLProtocol 调用 Fastify 内存 SQLite 联调。账户原有两项断言最初因多发默认偏好失败，修正生产代码后原断言通过。断网确认 10 元前 0 笔，重连写入后模拟响应丢失并重启，最终 1 次 POST、1 次回执查询到达服务端、1 笔转账、1 份回执、0 笔普通账单，余额 90 和 10 元。
- bash /tmp/p104/preview.sh 在 Chromium 320、375、430、820 宽度下验证取消、冲突、核对、隐私、深色大字号及横向溢出。bash /tmp/p104/native.sh 验证 186 份 Swift 普通及 DEBUG 语法、工程重复生成、plist、色板 5 项、构建诊断 6 项通过。隔离 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh 适配 Linux plutil 后报 line 24: xcodebuild: command not found。临时包适配 Combine、Keychain、CryptoKit 及网络依赖，不含 SwiftUI 或 Apple SDK。未提交、推送、部署。

P1-07 本轮验证
- bash /tmp/p107/test.sh 使用临时 Swift 6.2.3 和 SwiftPM 适配包，Swift 5、targeted 并发检查、警告视为错误。82 项通过，含 11 项模板、14 项离线、19 项账单编辑、29 项编辑器审计、2 项退款与键盘、6 项收入历史及 1 项真实 Fastify 内存 SQLite 联调。旧服务端冲突回归初次出现重新读取后键盘、撤销和选择账户失败，修复后同一测试通过。联调中两笔支出 13.34 元与 6.66 元，第二笔响应丢失，重启后仅查回执，最终 2 次 POST、2 笔账单、2 个回执和 −20.00 元余额。
- bash /tmp/p107/server-check.sh 在 /tmp/p107/validation 内按原锁文件安装，shared 和 server 构建通过。TZ=Asia/Shanghai 下 offline-bills、transactions 及 multiuser-isolation 三个测试文件共 125 项通过。没有修改服务端。
- bash /tmp/p107/preview.sh 在 Chromium 320、375、430、820 宽度下检查隐私、大字号、深色、失效重选、撤销、取消和横向溢出，通过。bash /tmp/p107/native.sh 检查 183 份 Swift 的普通和 DEBUG 语法、工程重复生成、色板 5 项、构建诊断 6 项和 plist 均通过。隔离运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，适配 Linux plutil 后停在 line 24: xcodebuild: command not found。SwiftPM 适配 Combine、Keychain、CryptoKit 与网络，不含 SwiftUI、Apple SDK、锁屏及签名。未提交、推送、部署。

P1-04 最终验证：
- /tmp/jizhang-validation 按原锁文件隔离安装，corepack pnpm --filter @jizhang/shared build 通过。该目录中 TZ=Asia/Shanghai corepack pnpm --filter @jizhang/server 的 typecheck、lint、build 和 test --maxWorkers=2 --minWorkers=1 --pool=threads 均通过，86 文件 1791 项。首次定向发现超安全整数金额返回 201，修正共用校验后原断言通过。
- bash /tmp/run-offline-swift.sh -Xswiftc -strict-concurrency=targeted -Xswiftc -warnings-as-errors 在临时 SwiftPM 包通过 45 项。含 14 项离线、19 项原账单编辑、5 项会话恢复、6 项工资和 1 项 Swift 经 URLProtocol 调用真实 Fastify 内存 SQLite 联调。13.34 元支出成功响应丢失，重启后只读一次回执，随后 20 元收入，期末余额 6.66 元。临时包适配了 Combine、Keychain、CryptoKit、网络及上传依赖，不能代替 SwiftUI 或 Apple SDK。
- bash /tmp/offline-verify.sh 检查 180 份 Swift 普通及 DEBUG 语法、工程重复生成及 plist 一致性。色板 5 项、构建诊断 6 项通过。Chromium 预览 320/375/430/820 宽度下隐私、状态切换及无溢出检查通过。既有 CRLF 会使普通 git diff --check 报错，按 cr-at-eol 检查变更通过，未改全局配置。
- RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh 初次因 plutil: command not found 停下。使用临时 Linux Swift 6.2.3 工具链适配 plutil 参数后，脚本通过颜色、工程生成和 plist 检查，随后报 clients/ios/scripts/ci-build.sh: line 24: xcodebuild: command not found。未跑原生构建、完整 XCTest、设备保护或真机，未提交、推送、部署。

工资修复最终验证：

- corepack pnpm --dir /tmp/jizhang-validation --filter @jizhang/server test --maxWorkers=2 --minWorkers=1 --pool=threads：85 文件、1779 项全量通过，日志 /tmp/jizhang-salary-server-final.log。首次全量有 3 项 stats 测试把工资分类收入算作普通收入，按新分类规则修正预期后通过，合计与余额断言保留。
- 此后新增隔离回归，定向 test test/multiuser-isolation.test.ts --maxWorkers=1 --minWorkers=1 --pool=threads：15 项通过（原 14 + 新 1），日志 /tmp/jizhang-salary-isolation.log。
- 同隔离目录 server typecheck、build、lint：通过。依赖仍用原锁文件的隔离安装，未为原工作区类型冲突修改认证代码。
- /tmp/jizhang-swift/usr/bin/swift test --package-path /tmp/jizhang-salary-swift -j 2：6 项工资相关测试通过，日志 /tmp/jizhang-salary-swift.log。临时包采用原 Foundation 模型、账单与流水状态机、原 URLProtocol 测试；用轻量包装及 Linux URLSession 传输替代 Combine/APIClient。不是原生网络、SwiftUI 或 Apple SDK 验证。
- 177 份 Swift 源码正常和 DEBUG 语法解析通过；色板 5 项通过；Xcode 工程重复生成一致，SalaryHistoryTests.swift 已入目标；相关空白检查通过。
- 未提交、推送、部署，未执行 Xcode 原生构建、完整 XCTest 或真机流程。


本轮 P1-05 最终验证（同锁文件隔离安装，不修改原工作区依赖）：

- corepack pnpm --dir /tmp/jizhang-validation --filter @jizhang/shared build：通过。
- corepack pnpm --dir /tmp/jizhang-validation --filter @jizhang/shared test --maxWorkers=1 --minWorkers=1 --pool=threads：421 项 / 14 文件通过，日志 /tmp/jizhang-p105-shared.log。
- corepack pnpm --dir /tmp/jizhang-validation --filter @jizhang/server test --maxWorkers=2 --minWorkers=1 --pool=threads：1772 项 / 84 文件通过，日志 /tmp/jizhang-p105-server.log。
- 同目录 server build、typecheck、lint 和 shared lint：全部通过，日志 /tmp/jizhang-p105-final-build.log。
- /tmp/jizhang-swift/usr/bin/swift test --package-path /tmp/jizhang-portable -j 2：13 项通过，含新增 5 项；只含原 Foundation 模型与金额工具，不含 SwiftUI、Combine、Apple SDK 或真实网络。
- 实际服务端 JSON → 原 Swift 模型解码/validated：默认范围、指定账户的历史月份、空范围共 3 例通过，临时程序 /tmp/jizhang-p105-main.swift。
- 176 份 Swift 源码的普通与 DEBUG swiftc -frontend -parse -swift-version 5 通过；python3 clients/ios/scripts/verify_palette.py 的 5 项通过。
- python3 clients/ios/scripts/generate_project.py 重复生成一致，预览脚本 node --check、相关 git diff --check 及新增文件空白检查通过。
- 初次定向测试中未来账单使用超出接口容许范围的日期，报 date is in the future；改为合法的 now + 1000 后保留原断言全部通过，没有修改生产日期限制。
- 没有 Xcode/Apple SDK，未声称原生构建、完整 XCTest 或真机通过；未提交、推送、部署。

以下为此前 P1-03/P1-06/P1-08 的验证及环境排雷记录：

- /tmp/jizhang-validation 按工作区相同锁文件隔离安装。corepack pnpm --dir /tmp/jizhang-validation --filter @jizhang/shared build，以及服务端 typecheck、lint、build 全通过。
- 共享 test --maxWorkers=1 --minWorkers=1 --pool=threads：411 项通过。
- 服务端 test --maxWorkers=2 --minWorkers=1 --pool=threads：最终全量 1748 项通过，日志 /tmp/jizhang-clean-server.log。
- 最初 pnpm test 错传双横线导致 worker 未限制，出现 pthread_create: Resource temporarily unavailable；正确传参并限制 worker 后通过。原工作区 typecheck 有 20 处 Fastify/cookie 类型依赖冲突，隔离锁文件安装后通过，未为此改认证代码。
- 首次隔离全量漏拷 docs/migrations/022-template-to-tag.sql，出现 ENOENT，补齐仓库原文件后定向及最终全量通过，未跳过断言。
- /tmp/jizhang-swift/usr/bin/swift test --package-path /tmp/jizhang-portable -j 2：8 项通过。临时包直接复制/抽取原 Foundation 模型、金额解析器与 Shared/LedgerFormat.swift；不含 SwiftUI、Combine、Apple 框架和真实网络。最初临时包漏抽 LedgerFormat，补入原实现后通过。
- 173 份 Swift 使用 swiftc -frontend -parse -swift-version 5，普通与 -D DEBUG 均通过。python3 clients/ios/scripts/verify_palette.py：5 项通过。工程连续生成一致，新增源码与测试均入目标，相关 git diff --check 和新增文件空白检查通过。
- Linux 无 Xcode、Apple SDK 和 iPhone，未运行原生类型检查、完整 XCTest、App Intents 元数据、模拟器布局、签名或真机验收。未提交、推送或部署。

# 4. 未完成事项与下一步第一条指令

先完整读取 HANDOFF.md、PROJECT.md 并核对 git status。P2-01 信用卡账单已开发。仅有 Linux 时按 PROJECT.md 第 5.3 节继续 P2-02 借入借出。先查 packages/shared/src/account-balance.ts、packages/server/src/services/account-balance-service.ts、transaction-service.ts、transfer-service.ts、stats-service.ts 和 clients/ios/Jizhang/Features/My/LedgerTransferEditor.swift。明确应收应付、本金、利息、部分归还与结清的事实来源，避免本金往返虚增收支，确认剩余金额可追溯。保留前期改动与换行差异。

P2-01 先升级服务端，无迁移。macOS / Xcode 26 运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，重点检查 LedgerCreditCardTests、testCreditCardAt375PointsWithPrivacyAndLargeText 及原有转账测试。在「我的 → 账户」新增信用卡与转出账户，点信用卡详情的「信用卡账单与还款」，设置 25 日出账、10 日还款，提前 3 天提醒。核对 100 元出账、20 元未出账、退款 30 元、部分还款 40 元后已出账待还 30 元。验证逾期和结清、关闭提醒、取消、冲突、失联重连、停用和换账号、隐藏金额及旧服务端 404。

P1-04 离线修改请先升级服务端，无迁移。macOS / Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，重点检查 LedgerOfflineEditTests 和 testOfflineEditsAt375PointsWithPrivacyAndLargeText。联网查看普通账单后从「账单 → 离线记账 → 最近查看」断网修改，切换两种布局、存草稿、重启、取消尚未发送的确认。另一设备先改备注、标签、资金用途或删除再恢复，旧提交均应失败，重读对照后再次确认。核对丢失响应、401、旧服务端、切换账号、锁屏和金额隐私。

P1-04 离线转账需先升级服务端，无迁移。在 macOS / Xcode 26 运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，包括 LedgerOfflineTransferTests.testOfflineTransfersAt375PointsWithPrivacyAndLargeText、LedgerTransferEditingTests 与 LedgerAccountEditingTests。在「我的 → 转账」缓存账户后断网，存草稿、强退、重启、确认同步、取消尚未发送项。另确认 10 元并模拟丢失响应，重启核对只入账一次。检查账户变动、服务端回退、锁屏、隐私、401 和换账号。

macOS / Xcode 26 按下方命令验收原有事项，另运行 LedgerBillTemplateTests，包括 testTemplatesAt375PointsWithPrivacyAndLargeText。两种模式互相切换，核对普通收入与支出、变动金额、重选、撤销、更新、删除、断网重启、锁屏、隐私与换账号。从退款切回普通收支并连续套用两次，确认前余额不变，确认后两笔各写一次。

P1-04：先升级服务端，无迁移。macOS / Xcode 26 运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh。优先核对下面的工资流程和 LedgerOfflineBillsTests 及 ScreenPreviewTests.testOfflineBillsAt375PointsWithPrivacyAndLargeText。联网获取选项后，断网冷启动，分别在速记和卡片中存未确认草稿及确认普通收支，强退并重启。核对重连后仅已确认内容入账一次、失效分类与停用账户需重选、回执丢失与显式重试、锁屏、隐私、401、登出及换账号。

最新优先：macOS/Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh。验证两个记账布局录入工资分类后个人收入记录页立即出现，普通收入和退款不混入；分类工资详情仍为原账单。逐笔检查「工资详情 → 更正为普通收入或退款」的退款原单选择、金额/日期/账户锁定、冻结比例、超时恢复和换账号。旧混入数据不会按备注自动更正；历史合并分配需先核对整组。新 transaction/salary 组合需要新 iOS 解码，请配套发布。


1. 先完整读取本文件、PROJECT.md 及对应关键实现，运行 git status --short -- clients/ios PROJECT.md HANDOFF.md docs/ui-preview packages/server。macOS/Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，重点检查新增 SwiftUI 与原 PaymentCaptureIntent 的 iOS 17 参数和宏兼容。Linux 语法通过不等于原生构建通过。
2. 原生验收 P1-05：收支统计 → 净资产历史趋势，检查 375pt、深色大字号、金额及曲线隐私、3/6/12/24/60 月、历史月份、排除及停用账户、刷新、404 和切换账号；核对当前账面与账户页、未来记录提示及历史不完整说明。原生验收 P1-03：4000 预算、2860 已用、含今天 10 天应为剩 1140、71.5%、每天 114；核对月界、隐私、分类、80%/100% 提醒重开去重及换账号。P1-06 核对月末、暂停恢复、生成不改余额、重复确认、忽略、失效账户及结果不明。P1-08 核对 375pt 深色大字号、排序、全部隐藏、恢复、固定入口与深链。通过后再勾选相应任务。
3. 延续 P1-09：真机开启自动记账并配置 AI，系统快捷指令先截屏后识别付款截图，明确绑定截屏变量。微信与支付宝各验证一次，覆盖冷启动、锁屏、已有弹窗、连续触发、取消、缺时间/账户、退款/转账、断网重试、401 和换账号。短信/钱包输入尚未实现，先真机确定字段，勿发送整条短信。后续 P2/P3 仍待开发。P1-05、P1-07 已开发，勿重复实现。

# 5. 关键约束与已排雷结论

- P2-01 只管理类型 2 的信用卡。北京时间账单日全天计入本期，次日出账。还款日取账单日后首个指定日期，短月取月末。优先抵扣无日期期初欠款，再按出账先后抵扣，剩余用于未出账和溢缴款。期初欠款不推测逾期。只计实际到账账户，不联接退款原单。按当前设置与现有账目重算，账面余额包含未来记录，账期截至读取时刻。提醒仅在账户页显示，不会自动扣款或发送推送。

- P1-07 仅用于普通收支预填。模板列表隐藏金额时同步隐藏标签和备注，套用后的记账页仍可见可编辑内容。没有稳定账号编号时不启用。模板不保存日期、退款原单、确认状态或提交编号，不涉及已退役的分配模板。

- P1-04 支持普通收支新增和修改、转账新建。修改确认必须保留原单与用途版本，冲突后对照最新原单并显式重新确认。转账与普通收支分文件，转账每个账号只有一笔待同步或待核对。自动 POST 和 PATCH 仅限从未发送的确认，重试必须核对原编号与原字段，旧服务端不得接收既有离线请求。两端账户的 updatedAt 使用用户确认时看到的版本，重连不得静默替换。
- 工资、退款和修改转账仍用原在线流程。账户与分类选项不含余额。稳定用户编号缺失时禁用持久离线功能。旧服务端 404 时允许新建在线账单，既有离线请求不得降级到旧接口重发。前台同步依赖 NWPathMonitor 与有效登录，应用关闭期间不会后台同步。

- 工资分类账单保持原 transaction 来源，不创建第二笔工资，不因显示工资而自动分配。旧 salary_records 没有可靠类型信息，只能由用户显式更正。更正不支持历史整组合并分配猜分。请保留既有 P1 改动及工作区换行差异。

- P1-05 沿用当前未删除账户范围：汇总含停用账户、排除 includeInAssets=false；显式单选可核对排除账户。未保留期初生效日期和设置历史，openingBalanceEffectiveAt=null，期初暂计入所有历史点，所有非空历史范围 complete=false；不是当时已记录余额的快照。补记、编辑、删除与恢复会重算历史。
- P1-05 不新增迁移、不持久化余额；历史点按账务时间、对账记录与撤销时间回放。撤销早于调整生效时不产生临时负值。current 另含所有已记账的未来记录，与账户页一致；asOfNow 和曲线仅含对应时点前记录，未来影响单列。

- 用户最新要求不并行，全部在主会话执行。此前三次派生被服务返回 403，未产生代码，之后主会话顺序完成；不要再次派生。
- 金额整数分、毫秒时间戳、北京时间；余额汇总由服务端提供。预算按毛支出，退款单列，累计四用途资金独立，末级分类限额不猜测共享退款归属。
- 周期生成不入账，确认需用户明确操作。暂停规则恢复不补期间记录；停用账户保留规则游标和待确认项。
- 普通 iOS App 不能监听微信/支付宝通知。快捷指令先截屏后打开应用；原图本地 OCR，确认前不写账，渠道不等于真实账户。P1-09 沿用 operationId、APIClient.identity 和 ledgerRevision；App Intent UTI 已改 public.image 字面量，仍待原生复验。
- 起始已有约 195 个文件换行差异和 .claude/settings.local.json，禁止重置、暂存或误提交。本轮未提交、推送、部署。HANDOFF.md 不要顺手提交。临时依赖、Swift 工具链及日志均在 /tmp，新容器可能不存在。不得输出真实凭据、修改全局配置、删断言或跳过测试。
