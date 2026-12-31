# 1. 当前总目标与验收标准

产品定位：Jizhang 是个人记账软件，文档优先使用「个人收入记录」「日常收支记录」等生活用途说明；工资仅在来源判定、兼容接口及历史问题需要时具体说明。以下保留此前开发任务与待验收事项，当前功能总览见 PROJECT.md。

最新进度（2026-12-31 UTC）　P2-08 已完成服务端独立空间库、创建中断恢复、身份库 002、v1 / v2 完整备份与恢复。已验证旧库升级和重复启动、文件缺失错配、恢复早期快照后旧授权失效以及私账不变。共享 API 与 iOS 切换尚未接入，未部署。下一阶段先做真实认证路由和多连接隔离。

此前进度（2026-12-31 UTC）　P2-08 已按 PROJECT.md 第 5.0 节完成家庭共享账本的权限方案与隔离用例设计。详见 docs/family-ledger.md。新增真实私账集成回归和仅测试用的 SQLite 临时模型。未开放共享服务，未迁移数据，未修改 iOS。下一阶段先实现空间存储与完整备份恢复，再做共享路由与客户端切换。

此前进度（2026-12-31 UTC）　P2-07 消费异常提醒已完成共享规则、服务端、iOS 代码及 Windows 回归。验收要求四类提醒可调阈值、可忽略或关闭、可回到原单，任何操作都不改变账单或余额。先升级服务端，无新迁移。未部署，待 Xcode 原生验收。后续 P2-08 设计见最新进度。

此前进度（2026-12-31 UTC）　P2-06 年度收支报告已完成 shared、服务端、iOS 代码和 Windows 回归。已验证月度合计、跨年退款、结余率、同比限制、净资产变化与明细筛选。沿用年度统计接口，先升级服务端，无新增迁移。未部署，待 Xcode 验收。P2-07 见最新进度。

此前进度（2026-12-30 UTC）　P2-05 固定支出与订阅已完成 shared、服务端、iOS 代码和 Linux 验证。计划页可核对预计与实际支出，直接关联导入的账单，重复提交不能新增第二笔。先升级服务端，无新增迁移。未部署，原生验收待完成。P2-06 见最新进度。

此前进度（2026-12-30 UTC）　P2-04 存钱目标与进度提醒已完成 shared、服务端、iOS 代码及 Linux 回归。复用手动储备，已存进度不改变账户资产。先升级服务端，无新增迁移。尚未部署，待 Xcode 和真机验收。P2-05 见最新进度。

生产部署更新（2026-12-30 UTC）　已按用户要求发布当时的后端工作区，镜像 `jizhang:api-7161fdf-worktree-20261230-c8651982`。管理员账本已从 031 升至 033，私有账本按首次打开时升级；该快照截至 P2-03，不含 P2-04。P2-03 及此前任务的「未部署」保留开发时状态，当前后端发布记录以 PROJECT.md 为准。两包构建、类型检查、lint 及 shared 465 项、server 1,847 项测试通过；3 库完整备份、隔离恢复、重复启动与两个账号余额核对通过。最终停机 10.25 秒，生产 healthy，公网 health 200、新接口未认证 401。最终备份已在服务器及本机受保护目录留存，原生产镜像保留。未提交或推送 Git；iOS 原生构建、真机与真实 AI 验收仍待完成。

此前进度（2026-12-30 UTC）　P2-03 分期付款已完成 shared、服务端、iOS 代码和 Linux 回归。消费日确认全部支出，用已有还款转账核对，计划只调整本金出账时间。支持实际费用、提前结清、退货、取消和丢失回执恢复。先完整备份，再升级服务端至迁移 033。原生验收待完成，未部署。

此前进度（2026-12-30 UTC）　P2-02 借入借出已完成 shared、服务端、iOS 代码和 Linux 回归。借款本金改变实际余额与应收应付，利息单独记入收支。支持部分归还、单付利息、到期、结清和历史核对。先备份再升级服务端，迁移 032。原生验收待完成，未部署。

此前进度（2026-12-30 UTC）　P2-01 信用卡账单管理已完成 shared、服务端、iOS 代码与 Linux 回归。消费只记一次，部分还款走转账，退款归实际收款账户。先升级服务端，无迁移。未部署，原生验收待完成。

此前进度（2026-12-30 UTC）　P1-04 离线修改普通账单已完成服务端、iOS 和 Linux 回归。最近查看的普通账单可离线修改，草稿不写账，原单变动、删除或恢复后需重新核对。修改重试不能另建账单。未部署，原生验收待完成。

此前进度（2026-12-30 UTC）　P1-04 离线新建转账已完成服务端和 iOS 代码及 Linux 回归。未确认草稿不写账，确认后先保存，尚未发送可取消，结果未明只自动查回执。转出与转入账户各有版本保护。普通账单离线修改见最新进度。未部署，原生验收待完成。

此前进度（2026-12-30 UTC）　P1-07 常用记账模板已接入两套记账布局并通过 Linux 验证。套用后可编辑、撤销或取消，失效选项需重选，确认前不写账，连续录入不复用退款关联或操作编号。仍待 Xcode 和真机验收，未部署。

此前进度（2026-12-30 UTC）：按 PROJECT.md 仅 Linux 环境的下一步完成 P1-04 离线普通收支开发与 Linux 验证。验收要求草稿不写账、仅同步用户已确认的内容、重启后回执可核对、最多入账一次、服务器和用户隔离、余额仍以服务端为准。后续已接入转账新建和普通账单修改，原生验收仍待完成，未部署。

此前任务（2026-12-29）：在主会话中修复工资历史混入普通收入/退款，以及「记一笔」的工资分类不显示；要求来源可追溯、退款优先、收入只计一次、更正不改变到账金额和已确认比例，重试不重复、跨账号隔离。代码与 Linux 验证已完成，待 Xcode 原生验收，未部署。

在主会话顺序实现 PROJECT.md 的 P1-03、P1-05、P1-06 和 P1-08，并通过 Linux 回归；后续用 Xcode/iPhone 完成四项及原 P1-09 截屏识账的原生验收，余额可核对、确认前不写账、重试不重复、账号隔离。P1-04 普通收支已接入，详见上方最新进度。

# 2. 已完成改动清单

P2-08 独立存储与恢复（2026-12-31 UTC）
- packages/server/src/identity/schema.ts 新增身份库 002 和 identitySchemaVersion。identity/store.ts 接入 IdentityStore.spaces。spaces/store.ts 的 SpaceStore.create、recover、openActiveLedger 负责预留、发布、启动恢复和选库。spaces/ledger.ts 的 initializeSpace、verifySpace、freezeRestoredSpace 负责独立表、审计、索引修订和恢复撤权。db/index.ts 的 initializeDatabase 拒绝把空间库或身份库当私账。
- packages/server/src/cli-system.ts 更新 requiredFiles、verifyDatabase、verifySystemBackup、createSystemBackup、restoreSystemBackup，核对版本、集合、空间归属和状态，恢复后冻结空间。cli.ts 同步帮助。packages/server/test/cli-system.test.ts 的未来版本夹具改用当前身份库版本加一。新增 packages/server/test/family-space-storage.test.ts。更新 docs/family-ledger.md、docs/MULTIUSER.md、DEPLOY.md、README.md、PROJECT.md 与本文件。

P2-08 家庭共享账本设计（2026-12-31 UTC）
- docs/family-ledger.md 记录独立空间、定向邀请、角色、退出与撤权、回执、审计、导出、恢复、客户端隔离和分阶段验收。同步 docs/MULTIUSER.md、PROJECT.md 与本文件。
- packages/server/test/fixtures/family-space.sql 使用 TEMP 表和 space_permissions 视图。packages/server/test/family-space-policy.test.ts 的 accept、post 和 receipt 演示邀请、授权与回执顺序。packages/server/test/multiuser-isolation.test.ts 新增双向核对个人 CSV 和真实 SQLite 快照的集成回归。

P2-07 消费异常提醒（2026-12-31 UTC）
- packages/shared/src/spending-alerts.ts 新增 spendingAlertWindow、validateSpendingAlertSettings、detectSpendingAlerts 及相关类型，由 packages/shared/src/index.ts 导出。packages/shared/test/spending-alerts.test.ts 增加 14 项回归。
- packages/server/src/services/monthly-budget-service.ts 新增 MonthlyBudgetService.limits。packages/server/src/services/spending-alerts-service.ts 提供 SpendingAlertsService.list、change、按账号与月份忽略、分页版本和原单匹配。packages/server/src/routes/spending-alerts.ts 在 packages/server/src/app.ts 的认证上下文内注册 GET /spending-alerts 和 PUT /spending-alerts/settings、/spending-alerts/ignore。packages/server/test/spending-alerts.test.ts 增加 12 项，packages/server/test/multiuser-isolation.test.ts 增加 1 项。
- clients/ios/Jizhang/Features/Plan/ 下 SpendingAlerts.swift、SpendingAlertsStore.swift、SpendingAlertsView.swift 和 PlanView.swift 增加本月摘要、按月查看、版本校验、提醒设置、确认忽略和只读原单。clients/ios/JizhangTests/SpendingAlertsTests.swift、ScreenPreviewTests.swift 增加 5 项模型、4 项网络和 375pt 截图测试。同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/spending-alerts.html、README.md、USAGE.md、clients/ios/README.md、PROJECT.md 和本文件。

P2-06 年度收支报告（2026-12-31 UTC）
- packages/shared/src/stats-window.ts 的 AnnualReportCoverage 和 packages/shared/test/stats-window.test.ts 新增年度覆盖与比率规则。packages/server/src/services/stats-service.ts 的 report、annualAssets 复用同一时钟和快照，net-asset-history-service.ts 修正月份校验。packages/server/test/stats.test.ts、net-asset-history.test.ts、multiuser-isolation.test.ts 补充 10 项回归。
- clients/ios/Jizhang/Features/My/LedgerAnnualReport.swift、LedgerAnnualReportView.swift 新增响应校验、查询范围和年度展示。LedgerStatisticsModels.swift、LedgerStatisticsView.swift、LedgerStatisticsCharts.swift、LedgerNetAssetHistoryView.swift 接入入口、隐私、同比限制、资产追溯。clients/ios/JizhangTests/LedgerAnnualReportTests.swift、ScreenPreviewTests.swift 增加模型与截图用例。同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/annual-report.html、README.md、USAGE.md、clients/ios/README.md、PROJECT.md、HANDOFF.md。

P2-05 固定支出与订阅（2026-12-30 UTC）
- packages/shared/src/recurring.ts 的 firstPeriodAfter、recurringWindow 按锚定日计算到期窗口与下一期，packages/shared/test/recurring.test.ts 增加 8 项。
- packages/server/src/services/recurring-service.ts 的 generateDue、nextOpenDate、skipNext、occurrence 共用期次与跳过状态。services/fixed-expense-service.ts 的 FixedExpenseService.list、candidates、post 和 routes/recurring.ts 新增认证后的本月预计、续订提醒及实账核对。packages/server/test/fixed-expenses.test.ts 增加 11 项，multiuser-isolation.test.ts 增加 1 项。
- clients/ios/Jizhang/Features/Plan/FixedExpenses.swift、FixedExpensesView.swift、PlanView.swift 新增 FixedExpenseBook、FixedExpenseWrite、计划摘要、规则管理入口和逐笔核对。Features/My/LedgerRecurringView.swift 提示已入账时避免重复新增。clients/ios/JizhangTests/FixedExpenseTests.swift、ScreenPreviewTests.swift 增加模型、恢复和 375pt 截图用例。同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/fixed-expenses.html、README.md、USAGE.md、clients/ios/README.md、PROJECT.md 和本文件。

P2-04 存钱目标与进度提醒（2026-12-30 UTC）
- packages/shared/src/manual-goal-progress.ts 新增 requireSavingsTarget、computeSavingsProgress，复用整数分的缺口和进度计算。packages/shared/test/savings-goal.test.ts 新增 9 项。
- packages/server/src/services/financial-goal-store.ts、financial-goals-service.ts 和 routes/financial-goals.ts 接入 PUT /financial-goals/target、当前视图 savings、会话用户校验、期初与设置原子保存，沿用全局修订号及独立回执。packages/server/test/financial-goals.test.ts、financial-operation-ownership.test.ts 和 multiuser-isolation.test.ts 增加 7 项并扩展备份恢复验证。
- clients/ios/Jizhang/Features/Plan/SavingsGoal.swift、SavingsGoalView.swift、PlanView.swift 增加计划页摘要、设置、期初和进度更正、分页、提醒与隐私。Features/My/LedgerOnlineStore.swift 支持自定义方法、响应状态、回执路径与拒绝原因，保留借款和分期默认行为。clients/ios/JizhangTests/SavingsGoalTests.swift 新增 8 项，ScreenPreviewTests.swift 补充 375pt 截图用例与计划、首页的预算模拟响应。同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/savings-goal.html、USAGE.md、README.md、clients/ios/README.md、PROJECT.md 和本文件。

P2-03 分期付款（2026-12-30 UTC）
- packages/shared/src/credit-card.ts、installments.ts、index.ts 导出 cardCycles、installmentFlows 和 computeInstallment。packages/shared/test/installments.test.ts 新增 13 项，含北京日界、短月、尾差、金额边界和退货。
- packages/server/src/db/migrations/033-installments.ts、db/migrate.ts、app.ts、routes/installments.ts、services/installment-service.ts 增加计划和转账关联、保护触发器、InstallmentService.list/options/post 和认证接口。services/credit-card-service.ts 分期出账，transaction-refunds.ts 核对已到账本卡的份额，transaction-service.ts、transaction-types.ts、transfer-service.ts 与 master-data-service.ts 保护关联记录及卡类型。packages/server/test/installments.test.ts、db.test.ts 和 multiuser-isolation.test.ts 共增加 13 项。
- clients/ios/Jizhang/Features/My/LedgerInstallments.swift、LedgerInstallmentsView.swift、MyView.swift 和 LedgerCreditCardView.swift 接入模型、分期表和两处入口。LedgerTransferEditor.swift 绑定目标卡和当前会话，LedgerCatalogModels.swift、LedgerCatalogViews.swift、Features/Home/LedgerModels.swift、Features/Bills/LedgerBillDetailCard.swift 展示关联保护。Features/My/LedgerOnlineStore.swift 从 LedgerLoans.swift 提取通用确认与回执核对，LedgerLoansView.swift 复用账单详情，Features/Bills/LedgerOfflineBills.swift 按操作类型保存独立受保护的待核对请求。
- clients/ios/JizhangTests/LedgerInstallmentTests.swift、ScreenPreviewTests.swift、clients/ios/Jizhang.xcodeproj/project.pbxproj 增加 6 项模型及状态回归、375pt 截图用例与工程引用。同步 docs/ui-preview/installments.html、README.md、USAGE.md、DEPLOY.md、clients/ios/README.md、packages/server/src/db/migrations/README.md、PROJECT.md 和本文件。

P2-02 借入借出（2026-12-30 UTC）
- packages/shared/src/loans.ts、account-balance.ts、index.ts 增加 computeLoan、loanTotals、loanMovement 和本金净流量。packages/shared/test/loans.test.ts 覆盖 17 项。
- packages/server/src/db/migrations/032-loans.ts、db/migrate.ts、app.ts、routes/loans.ts、services/loan-service.ts 与 loan-movements.ts 增加借款与归还事件、LoanService、readLoanMovements、GET/POST /loans、POST /loans/:id/repayments。services/account-balance-service.ts、credit-card-service.ts、net-asset-history-service.ts 接入本金，transaction-service.ts、transaction-types.ts 返回 loanId 并保护利息账单。packages/server/test/loans.test.ts、db.test.ts 与 multiuser-isolation.test.ts 增加 10 项。
- clients/ios/Jizhang/Features/My/LedgerLoans.swift、LedgerLoansView.swift、MyView.swift 和 Home/LedgerModels.swift 接入 LedgerLoanStore、核对页、账户总览和余额构成。Bills/LedgerOfflineBills.swift 独立保存待核对请求，Bills/LedgerBillDetailCard.swift 保护关联利息操作，Bills/LedgerBillDates.swift 与 My/LedgerCreditCard.swift 共用北京日期校验。clients/ios/JizhangTests/LedgerLoanTests.swift、ScreenPreviewTests.swift 新增模型、恢复和截图用例。
- 同步 clients/ios/Jizhang.xcodeproj/project.pbxproj、docs/ui-preview/loans.html、packages/server/src/db/migrations/README.md、DEPLOY.md、USAGE.md、README.md、clients/ios/README.md、PROJECT.md 和本文件。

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

P2-08 独立存储与恢复（2026-12-31 UTC）
- Linux 在 /tmp 隔离目录复制两包源码、配置、测试和 docs/migrations，corepack pnpm install --frozen-lockfile。原身份与维护基线 28 项通过。新增中断场景最初有 3 项复现旧 CLI 未拒绝创建中的空间，修复后通过。两包 build、typecheck、lint、TZ=Asia/Shanghai 下 test --pool=forks --minWorkers=1 --maxWorkers=2 全量 shared 498 项、server 1,929 项通过。docs/family-ledger.md 第 7 节五组共 93 项通过，其中独立存储 22 项。
- 编译后的 node dist/cli.js 在临时目录执行 backup-all、verify-all、restore-all，恢复后重复启动两次，私账余额分别为 −250 分和 0 分，共享支出 1,234 分、余额 −1,234 分，空间已冻结、无有效授权。原四库包再次验证通过。未接入真实共享路由，未运行原生验收，未提交、推送或部署。

P2-08 家庭共享账本设计（2026-12-31 UTC）
- Linux 在 /tmp 下复制当前两包源码、测试及 docs/migrations，按原锁文件 corepack pnpm install --frozen-lockfile。两包 build、typecheck、lint 通过。TZ=Asia/Shanghai 下两包 test --minWorkers=1 --maxWorkers=2 --pool=forks 全量 shared 498 项、server 1,907 项通过。含 17 项临时权限模型测试和 26 项多账号隔离测试（新增 1 项）。按 docs/family-ledger.md 第 7 节复跑两组共 43 项通过。
- 临时模型只在内存 SQLite 中验证，不能替代真实共享 API、并发、恢复演练或 iOS 缓存验收。未提交、推送或部署。

P2-07 消费异常提醒（2026-12-31 UTC）
- Windows 复用 .tmp-annual 原锁文件依赖。初测 404、date is in the future.，保留普通创建校验，通过库内已有记录测试未来支出。普通 CSV 仅保留日期，拆成同日导入和真实跨月时间两项测试。两包 build、typecheck、lint 通过。TZ=Asia/Shanghai 下 vitest run --pool=forks --minWorkers=1 --maxWorkers=2 全量 shared 498 项、server 1,889 项通过。覆盖阈值精度、同毫秒多笔、零预算、跨页更新、退款转账、低样本、忽略回滚、备份重开和账号隔离。
- Swift 6.2.3 Windows -swift-version 5 通过 210 份普通和 DEBUG 语法解析，5 项模型 XCTest、4 项模拟网络 XCTest。后者使用已有 URLProtocol，临时替换 Combine、钥匙串并仅提取请求所需源码。9 份真实 Fastify 内存 SQLite 响应共 69 条提醒通过 Swift 校验，包括两页 58 条拼接、错误账号、零预算和最大安全分。工程两次生成一致，色板 5 项、构建诊断 6 项通过。诊断脚本通过进程 PATH 临时加入 Git Bash 与 python3，未改全局配置。
- Chrome/Playwright 验证 docs/ui-preview/spending-alerts.html 在 320、375、430、820、1024 宽度的计划入口、调整阈值、忽略、原单、切月、隐私、深色大字及空月。固定数据在纽约时区浏览器的 10,584 组组合与共享规则一致。没有 Apple SDK 和 Xcode，未完成原生构建、完整 XCTest、模拟器及真机验收。未暂存、提交、推送或部署。

P2-06 年度收支报告（2026-12-31 UTC）
- Windows 在 .tmp-annual 按原锁文件隔离安装，pnpm 10.12.2。新增测试先复现 annual 缺失、12/24/60 月拒绝。Vitest 线程池首次异常退出，改用进程池。两包 build、typecheck、lint 通过。TZ=Asia/Shanghai 下 vitest run --pool=forks --minWorkers=1 --maxWorkers=2 全量 shared 484 项、server 1,876 项通过。
- 在 Windows 使用 Swift 6.2.3 的 swift-frontend 和本机链接器运行 4 项模型 XCTest，7 组 Fastify 内存 SQLite 响应由 Swift 验证。仅包含相关 Foundation 源码。206 份 Swift 源码普通及 DEBUG 语法、工程重复生成、plist、色板 5 项和构建诊断 6 项通过。诊断脚本需 Git Bash 和 python3，本轮临时补齐命令路径，未改系统配置。Chrome 在 320/375/430/820 宽度检查深色大字、隐藏金额、空年份、明细和横向溢出通过。无 Xcode 和 Apple SDK，未运行 SwiftUI 编译、完整 XCTest、模拟器或真机。未提交、推送或部署。

P2-05 固定支出与订阅
- bash /tmp/fixed/server.sh targeted 和 full 在与仓库锁文件一致的隔离依赖下通过 shared、server 构建、类型检查、lint 与北京时间全量 482、1,866 项。新增测试先复现 404。闰年模拟时钟跳过会话有效期，测试重新登录。补充候选版本校验后停用账户先返回 409，改为先校验账户，保留原 400 断言。已覆盖 CSV 导入、备份重开、跨用户隔离、并发导入、冲突和回滚。
- TZ=Asia/Shanghai bash /tmp/fixed/test.sh 的 Swift 6.2.3 临时适配包通过 161 项，另在 UTC 和 America/Los_Angeles 通过 6 项新测试。URLProtocol 联调 Fastify 内存 SQLite，会员预计 30 元，关联已导入 32.50 元，丢失成功响应后重启只查一次回执。2 次 POST（生成、关联）、1 笔账单、2 份回执，余额 −32.50 元，预算已用 32.50 元。临时适配 Combine、Keychain、CryptoKit 和网络，未验证 Apple SDK。
- bash /tmp/fixed/preview.sh 通过 Chromium 320、375、430、820 宽度与隐私、深色大字号、关联、取消、跳过、提醒和暂停检查。bash /tmp/fixed/native.sh 通过 203 份 Swift 普通和 DEBUG 语法、重复生成工程、plist、色板 5 项和构建诊断 6 项。隔离执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh 适配 Linux plutil 后停于 line 24: xcodebuild: command not found。未提交、推送、部署。

P2-04 存钱目标与进度提醒
- bash /tmp/goals/server.sh full 在原锁文件隔离安装下通过 shared、server 构建、类型检查、lint 与北京时间全量 474 项、1,854 项。原目标 34 项通过，新增测试起初复现 PUT 返回 404，未登录写入测试补齐 CSRF 条件后区分 401 与 403。最终通过目标、历史、北京日界、超额、更正、回执失败回滚、新旧账本账号隔离及备份恢复。
- TZ=Asia/Shanghai bash /tmp/goals/test.sh 以 Swift 6.2.3、Swift 5 模式、targeted 并发和警告视为错误通过 152 项。另在 UTC 和 America/Los_Angeles 通过 8 项存钱测试和 1 项 Swift 经 URLProtocol 联调 Fastify 内存 SQLite。期初 200 元、存入 800 元达标后丢失成功响应，重启仅查一次回执，取出 300 元后改为 100.01 元，再更正期初至 300.01 元、关闭提醒、删除取出记录。最终 2 次 POST、3 次 PUT、1 次 PATCH、1 次 DELETE、7 份回执，已存 1,100.01 元，账户余额、真实账单和转账笔数均为零。临时适配 Combine、Keychain、CryptoKit 和网络，不含 SwiftUI 和 Apple SDK。
- bash /tmp/goals/preview.sh 在 Chromium 320、375、430、820 宽度通过隐私、深色大字号、取消、超额、更正、达标和关闭提醒。bash /tmp/goals/native.sh 通过 200 份 Swift 普通与 DEBUG 语法、重复生成工程、plist、色板 5 项、构建诊断 6 项。隔离执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，适配 Linux plutil 后停在 line 24: xcodebuild: command not found。未提交、推送或部署。

P2-03 分期付款
- bash /tmp/inst/server.sh full 在同锁文件隔离安装下通过 shared 和 server 构建、类型检查、lint 及 TZ=Asia/Shanghai 全量 465 项、1,847 项。初始接口未接入，选项为空；首次 typecheck 报 transaction-refunds.ts 的 TS2345（number | null），改为只取直接或完整有效分摊并处理空值后通过。已验证 032 升级、重复打开、快照恢复、认证隔离、跨计划共享一笔转账、同卡共享退款按份额抵扣和失败回滚。
- bash /tmp/inst/test.sh 在 Swift 6.2.3 的 Linux SwiftPM 临时包以 Swift 5、targeted 并发检查及警告视为错误通过 144 项。最初状态测试把 paidCents 键名一并替换，修正测试输入后原断言通过。Swift 经 URLProtocol 联调真实 Fastify 内存 SQLite，100.01 元分 3 期，首笔已转入 33.34 元，核对本金 33.33 元、新增费用 0.01 元。丢弃成功响应后重启，2 次 POST（建计划、核对还款）、1 次查回执、1 笔转账、1 笔费用、2 份回执，信用卡余额 −66.68 元，支出 100.02 元。临时包适配 Combine、Keychain、CryptoKit 及网络，未验证 Apple SDK。
- bash /tmp/inst/preview.sh 通过 Chromium 320、375、430、820 宽度的核对、退货、提前结清、取消、深色大字号和隐私检查。bash /tmp/inst/native.sh 通过 197 份 Swift 普通及 DEBUG 语法、重复生成工程、plist、色板 5 项和构建诊断 6 项。隔离运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh 适配 Linux plutil 后停在 line 24: xcodebuild: command not found。未提交、推送或部署。

P2-02 借入借出
- bash /tmp/loans/server.sh full 使用同锁文件隔离依赖，shared 和 server 的 build、typecheck、lint 通过。TZ=Asia/Shanghai 下 452 项及 1,834 项全量通过。首次接口测试 404，路由接入后通过。最初 typecheck 报 TS6133，补齐跨账户测试后通过。覆盖迁移 031 到 032、重复初始化、备份恢复、跨账号隔离、超额、并发与回滚。
- bash /tmp/loans/test.sh 在 Linux Swift 6.2.3 临时 SwiftPM 适配包通过 138 项，含 7 项新增 Swift 测试和 1 项 URLProtocol 联调真实 Fastify 及内存 SQLite。借入 1,000 元，归还本金 300 元并支付 20 元利息，丢失响应重启后服务端共收到 2 次 POST、1 次查回执，保存 1 笔归还、1 笔利息账单及 2 份回执。余额 680 元、应付 700 元、净值 −20 元。Linux 适配了 Combine、Keychain、CryptoKit 和网络，未验证 Apple SDK。
- bash /tmp/loans/preview.sh 已在 Chromium 验证 320、375、430、820 宽度下取消、超额、部分归还、结清、深色大字号及隐私。bash /tmp/loans/native.sh 通过 193 份 Swift 普通及 DEBUG 语法、重复生成工程、plist、5 项色板与 6 项构建诊断。隔离运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh 适配 Linux plutil 后停在 line 24: xcodebuild: command not found。未提交、推送或部署。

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

1. 先完整读取 HANDOFF.md、PROJECT.md、docs/family-ledger.md，核对 git status --short。阅读 packages/server/src/spaces/ledger.ts、spaces/store.ts、identity/store.ts、app.ts、plugins/auth.ts、tenancy/context.ts 和 test/family-space-storage.test.ts、family-space-policy.test.ts、fixtures/family-space.sql、multiuser-isolation.test.ts。下一阶段按设计第 2 至 4 节，在同一认证上下文明确区分身份、私账和空间路由。先实现空间创建与列表、独立连接租用和逐请求验证，再接入邀请、成员、账务回执、审计与限定导出。用真实 Fastify 和多连接核对撤权顺序，保持 iOS 入口关闭。保留原有未提交改动与换行风格。
2. P2-07 发布需先升级服务端，无新迁移。在 macOS / Xcode 26 运行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，重点核对 SpendingAlertsTests、SpendingAlertsStoreTests、testSpendingAlertsAt375PointsWithPrivacyAndLargeText 与计划页预览。真机从「计划 → 消费异常提醒」核对单笔 1,000 元、跨月相邻同额支出、同日零点导入、低样本和前三月月均的两倍。月预算 4,000 元，支出 3,200 元忽略后到 4,000 元应再次提示。核对原单只读、停用账户、关闭再开、余额不变、隐私、锁屏、翻页冲突、401/404、失联重读和换账号。此前原生验收按下文保留。

P2-06 先升级服务端，无新增迁移。macOS / Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，重点检查 LedgerAnnualReportTests、testAnnualReportAt375PointsWithPrivacyAndLargeText、原统计与净资产历史。从「收支统计 → 年度收支报告」核对 12 个月、当年和缺月的比率、上年对比、跨年退款、资产范围与历史不完整提示、明细账户筛选、375pt 深色大字、锁屏、刷新、换账号及旧服务器。

P2-05 先升级服务端，无新增迁移。macOS / Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，检查 FixedExpenseTests、testFixedExpensesAt375PointsWithPrivacyAndLargeText、原周期编辑和计划页。由「计划 → 固定支出与订阅」核对预计 30 元、导入支出 32.50 元，关联后已核对实支和预算已用各 32.50 元，全账本只有一笔支出。验证暂停、恢复、删除规则、改金额、跳过、提醒、跨月、分页、另一设备导入、断网重启、锁屏、隐私和换账号。

P2-04 先升级服务端，无新增迁移。在 macOS / Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，检查 SavingsGoalTests、testSavingsGoalAt375PointsWithPrivacyAndLargeText 及原有借入借出、分期和计划页回归。从「计划 → 存钱目标」设置目标 1,000 元、期初 200 元，存入 800 元达标，取出 300 元后缺口 300 元。核对更正、删除、关闭提醒、跨北京日界、翻页、账户与四用途资金不变、旧服务端、隐私、锁屏、丢失响应重启和换账号。

P2-03 先制作并验证完整备份，升级服务端并完成迁移 033。macOS / Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，重点检查 LedgerInstallmentTests、testInstallmentsAt375PointsWithPrivacyAndLargeText、借款、信用卡和转账回归。从「我的 → 账本工具 → 分期付款」及信用卡账单进入。设 25 日出账、10 日还款，消费 100.01 元，3 期预计费用 0.05 元，每期本金 33.33、33.34、33.34 元，预计费用 0.01、0.02、0.02 元。首期转入 33.34 元并核对实际费用 0.01 元，剩余本金 66.68 元，支出合计 100.02 元。再核对提前结清、共享退款、取消、超额、已记费用不重复、两计划共用转账、停用、锁屏、丢失响应重启、隐私、旧服务端和换账号。

P2-02 先备份、升级服务端并完成迁移 032。macOS / Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，重点检查 LedgerLoanTests、testLoansAt375PointsWithPrivacyAndLargeText 和原有信用卡、账单详情测试。从「我的 → 账本工具 → 借入借出」验证借入 1,000 元、还本 300 元、付息 20 元后账户余额 680 元、应付 700 元、支出 20 元、净值 −20 元。再核对借出与跨账户收回、只收利息、归还全部、逾期、利息账单详情与禁止单独修改、取消、停用、冲突、丢失响应重启、隐私、锁屏、旧服务端和换账号。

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

- P2-08 方案不改 ledger_bindings 或复用个人 AI。现有 registerTenantHooks 会租用私账，createRouteServices 会缓存操作人。共享路由须独立选库，并在同一认证上下文逐请求校验操作人。撤权或改权后，授权检查必须早于回执重放。身份库 002 使用 v2 完整备份，恢复活跃空间一律冻结。未提供解冻命令，不能凭旧快照或管理员身份重新授权。SpaceStore.openActiveLedger 仅供内部使用，调用者负责关闭和逐次授权。空间成员、邀请和状态的触发器递增 index_revision，创建和启动时核对 indexed_revision，同步候选索引。后续成员变更提交后也需及时同步。

- P2-07 仅应用内核对，北京整月已记毛支出，含已有未来日期。只读未删除的支出，不联接退款或转账。默认阈值为 1,000 元、5 分钟、前三月月均的 200%、预算 80%。分类当月和前三月各至少 3 笔。疑似重复只比较同账户、同分类、同金额的相邻两笔。普通 CSV 只有日期，不可自动判重删除。分项 null 关闭，总开关保留已存分项。忽略按月份、类型、分类、对应阈值和单笔关键事实绑定，预算触及限额重新提示。原月度预算详情的提醒独立。任何提醒写入只更新当前用户所属账本的 settings。

- P2-06 保持原 GET /stats/report?kind=year。annual 只在年度响应提供。以北京时间和当次账户筛选为准，只有自然年结束且 12 个月都有收支才计算正收入的结余率，上年同样覆盖 12 个月才展示同比。缺少 annual 时不得在流向图补算年结余率。全年收支包含未来日期的已记记录，回溯资产只到年末或当前时刻。净资产变化与收支结余分别核对。

- P2-05 复用周期规则与期次，服务器 TZ=Asia/Shanghai。预计按计划日与快照金额，实支按有效关联支出的入账日期和金额。只生成支出待确认项，每条规则每次最多补最近 12 期。关联需明确选择同账户前后 3 天的原账单，新增需复核完整候选版本。提醒仅在应用内显示，默认提前 3 天，0 为当天，null 关闭。暂停和删除规则均不改变商家订阅。完整备份保留关联和回执。使用通用操作回执。

- P2-04 每个账本一个个人存钱目标，已存沿用手动 reserve 期初和存取。投资本金、四用途余额与旧月计划推算的参考目标分开。提醒仅在计划页和详情显示，目标日全天有效，0 为当天，null 关闭。不计实际资产或收支，不发推送。旧服务端缺 savingsVersion 时提示升级。使用 /financial-goals/operations/:operationId 独立回执，不能改查通用回执。

- P2-03 仅限设置了账期的信用卡，期数 2 至 60，从原消费所属账期开始。原单支出和负债记一次，每期本金和预计费用均摊尾差。按转账时间将尚未记录的实际费用计入信用卡支出。不自动创建还款或未来费用。核对一次选一笔已有转账，允许分次使用可用金额。仅已到账本卡且明确归属的退款从尾期抵扣未还本金。分期进度与全卡最早欠款抵扣分开。取消解除计划和关联，不删除实际记录。CSV 不含计划，已有分期时不可直接回退到旧服务端继续记账。

- P2-02 借款和归还按时间顺序追加，确认后无单笔撤销。剩余本金、到期状态及利息合计由事件计算。可只付利息，最后一笔利息需在结清时一并记录。本金不进入普通账单或转账，实际利息在同一事务生成一笔关联账单。应收应付独立于实际账户是否计入总览。仅支持在线确认，结果未明先查询回执，不能自动重发。账单与转账 CSV 不含本金。已有借款时旧服务端会漏算本金，不可直接回退后继续记账。

- P2-01 只管理类型 2 的信用卡。北京时间账单日全天计入本期，次日出账。还款日取账单日后首个指定日期，短月取月末。优先抵扣无日期期初欠款，再按出账先后抵扣，剩余用于未出账和溢缴款。期初欠款不推测逾期。只计实际到账账户，不联接退款原单。按当前设置与现有账目重算，账面余额包含未来记录，账期截至读取时刻。提醒仅在账户页显示，不会自动扣款或发送推送。

- P1-07 仅用于普通收支预填。模板列表隐藏金额时同步隐藏标签和备注，套用后的记账页仍可见可编辑内容。没有稳定账号编号时不启用。模板不保存日期、退款原单、确认状态或提交编号，不涉及已退役的分配模板。

- P1-04 支持普通收支新增和修改、转账新建。修改确认必须保留原单与用途版本，冲突后对照最新原单并显式重新确认。转账与普通收支分文件，转账每个账号只有一笔待同步或待核对。自动 POST 和 PATCH 仅限从未发送的确认，重试必须核对原编号与原字段，旧服务端不得接收既有离线请求。两端账户的 updatedAt 使用用户确认时看到的版本，重连不得静默替换。
- 工资、退款和修改转账仍用原在线流程。账户与分类选项不含余额。稳定用户编号缺失时禁用持久离线功能。旧服务端 404 时允许新建在线账单，既有离线请求不得降级到旧接口重发。前台同步依赖 NWPathMonitor 与有效登录，应用关闭期间不会后台同步。

- 工资分类账单保持原 transaction 来源，不创建第二笔工资，不因显示工资而自动分配。旧 salary_records 没有可靠类型信息，只能由用户显式更正。更正不支持历史整组合并分配猜分。请保留既有 P1 改动及工作区换行差异。

- P1-05 沿用当前未删除账户范围：汇总含停用账户、排除 includeInAssets=false；显式单选可核对排除账户。未保留期初生效日期和设置历史，openingBalanceEffectiveAt=null，期初暂计入所有历史点，所有非空历史范围 complete=false；不是当时已记录余额的快照。补记、编辑、删除与恢复会重算历史。
- P1-05 不新增迁移、不持久化余额；历史点按账务时间、对账记录与撤销时间回放。撤销早于调整生效时不产生临时负值。current 另含所有已记账的未来记录，与账户页一致；asOfNow 和曲线仅含对应时点前记录，未来影响单列。

- 2026-12-31 用户明确要求可并行的任务使用子代理。P2-07 已并行处理规则、Swift、交互预览与服务端，由主会话汇总验证。此前仅在主会话顺序开发的要求已被本次明确指令更新。
- 金额整数分、毫秒时间戳、北京时间；余额汇总由服务端提供。预算按毛支出，退款单列，累计四用途资金独立，末级分类限额不猜测共享退款归属。
- 周期生成不入账，确认需用户明确操作。暂停规则恢复不补期间记录；停用账户保留规则游标和待确认项。
- 普通 iOS App 不能监听微信/支付宝通知。快捷指令先截屏后打开应用；原图本地 OCR，确认前不写账，渠道不等于真实账户。P1-09 沿用 operationId、APIClient.identity 和 ledgerRevision；App Intent UTI 已改 public.image 字面量，仍待原生复验。
- 起始已有约 195 个文件换行差异和 .claude/settings.local.json，禁止重置、暂存或误提交。本轮未提交、推送、部署。HANDOFF.md 不要顺手提交。早期 Linux 临时依赖与日志在 /tmp，Windows 验证在忽略目录 .tmp-annual 内，换环境需重建。不得输出真实凭据、修改全局配置、删断言或跳过测试。
