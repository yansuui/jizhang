# 1. 当前总目标与验收标准

最新任务（2026-12-29）：在主会话中修复工资历史混入普通收入/退款，以及「记一笔」的工资分类不显示；要求来源可追溯、退款优先、收入只计一次、更正不改变到账金额和已确认比例，重试不重复、跨账号隔离。代码与 Linux 验证已完成，待 Xcode 原生验收，未部署。

在主会话顺序实现 PROJECT.md 的 P1-03、P1-05、P1-06 和 P1-08，并通过 Linux 回归；后续用 Xcode/iPhone 完成四项及原 P1-09 截屏识账的原生验收，余额可核对、确认前不写账、重试不重复、账号隔离。P1-04 离线记账仍未开发。

# 2. 已完成改动清单

本轮工资修复（2026-12-29，接在 P1-05 之后）：

- 根因证据：历史提交 a039921 的 clients/ios/Jizhang/Features/Plan/PlanEditorViews.swift 中 PlanIncomeEditor 以「新增收入分配」承接所有收入，却调用 /salaries；salary_records 没有分类和退款标记，无法从现存事实自动区别误记。现行工资列表又只读该表，遗漏 transactions 内的工资分类。
- packages/server/src/services/salary-classification.ts：统一判定收入方向、非退款、内置工资 ID 或精确工资分类名。备注和比例分配不决定工资类型；保留已删除分类的历史归属。
- packages/server/src/services/ledger-entries.ts、stats-service.ts：工资历史合并两种来源；交易来源保留 transaction，kind=salary。退款优先，分类账单不复制为独立工资，收入统计只计一次。收入分类合计改从分类事实汇总，以免工资小计扩大后错误扣除工资分类。
- packages/server/src/services/salary-correction-service.ts、financial-fund-income-allocation.ts、routes/budget.ts：新增 POST /salaries/:id/correction，expectedSalary 快照与 operationId 单事务回执；替换来源并软删旧工资，保留金额、日期、账户和单笔冻结比例。历史合并分配、待核对分配及残缺来源拒绝猜测。无新迁移。
- clients/ios/Jizhang/Features/My/LedgerCatalogViews.swift、LedgerCatalogModels.swift：工资列表改用可分页的统一工资筛选，隐藏金额；独立工资详情新增显式更正入口和事实快照。已更正后展示成功状态。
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

最新优先：macOS/Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh。验证两个记账布局录入工资分类后工资列表立即出现，普通收入和退款不混入；分类工资详情仍为原账单。逐笔检查「工资详情 → 更正为普通收入或退款」的退款原单选择、金额/日期/账户锁定、冻结比例、超时恢复和换账号。旧混入数据不会按备注自动更正；历史合并分配需先核对整组。新 transaction/salary 组合需要新 iOS 解码，请配套发布。


1. 先完整读取本文件、PROJECT.md 及对应关键实现，运行 git status --short -- clients/ios PROJECT.md HANDOFF.md docs/ui-preview packages/server。macOS/Xcode 26 执行 RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh，重点检查新增 SwiftUI 与原 PaymentCaptureIntent 的 iOS 17 参数和宏兼容。Linux 语法通过不等于原生构建通过。
2. 原生验收 P1-05：收支统计 → 净资产历史趋势，检查 375pt、深色大字号、金额及曲线隐私、3/6/12/24/60 月、历史月份、排除及停用账户、刷新、404 和切换账号；核对当前账面与账户页、未来记录提示及历史不完整说明。原生验收 P1-03：4000 预算、2860 已用、含今天 10 天应为剩 1140、71.5%、每天 114；核对月界、隐私、分类、80%/100% 提醒重开去重及换账号。P1-06 核对月末、暂停恢复、生成不改余额、重复确认、忽略、失效账户及结果不明。P1-08 核对 375pt 深色大字号、排序、全部隐藏、恢复、固定入口与深链。通过后再勾选相应任务。
3. 延续 P1-09：真机开启自动记账并配置 AI，系统快捷指令先截屏后识别付款截图，明确绑定截屏变量。微信与支付宝各验证一次，覆盖冷启动、锁屏、已有弹窗、连续触发、取消、缺时间/账户、退款/转账、断网重试、401 和换账号。短信/钱包输入尚未实现，先真机确定字段，勿发送整条短信。P1-04 离线、P1-07 常用模板及后续 P2/P3 仍未实现；P1-05 已开发，勿重复实现。

# 5. 关键约束与已排雷结论

- 工资分类账单保持原 transaction 来源，不创建第二笔工资，不因显示工资而自动分配。旧 salary_records 没有可靠类型信息，只能由用户显式更正。更正不支持历史整组合并分配猜分。请保留既有 P1 改动及工作区换行差异。

- P1-05 沿用当前未删除账户范围：汇总含停用账户、排除 includeInAssets=false；显式单选可核对排除账户。未保留期初生效日期和设置历史，openingBalanceEffectiveAt=null，期初暂计入所有历史点，所有非空历史范围 complete=false；不是当时已记录余额的快照。补记、编辑、删除与恢复会重算历史。
- P1-05 不新增迁移、不持久化余额；历史点按账务时间、对账记录与撤销时间回放。撤销早于调整生效时不产生临时负值。current 另含所有已记账的未来记录，与账户页一致；asOfNow 和曲线仅含对应时点前记录，未来影响单列。

- 用户最新要求不并行，全部在主会话执行。此前三次派生被服务返回 403，未产生代码，之后主会话顺序完成；不要再次派生。
- 金额整数分、毫秒时间戳、北京时间；余额汇总由服务端提供。预算按毛支出，退款单列，累计四用途资金独立，末级分类限额不猜测共享退款归属。
- 周期生成不入账，确认需用户明确操作。暂停规则恢复不补期间记录；停用账户保留规则游标和待确认项。
- 普通 iOS App 不能监听微信/支付宝通知。快捷指令先截屏后打开应用；原图本地 OCR，确认前不写账，渠道不等于真实账户。P1-09 沿用 operationId、APIClient.identity 和 ledgerRevision；App Intent UTI 已改 public.image 字面量，仍待原生复验。
- 起始已有约 195 个文件换行差异和 .claude/settings.local.json，禁止重置、暂存或误提交。本轮未提交、推送、部署。HANDOFF.md 不要顺手提交。临时依赖、Swift 工具链及日志均在 /tmp，新容器可能不存在。不得输出真实凭据、修改全局配置、删断言或跳过测试。
