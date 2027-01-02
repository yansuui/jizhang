## 1. 当前总目标与验收标准

确认微信钱包账单列表、微信支付单张及连续付款凭证和本轮分栏修复能通过构建，真机能逐笔审核，确认前不写账，重试不重复。

## 2. 已完成改动清单

用户已推送 `04d2003` 到 GitHub main，远端已核对。此次推送包括以下识账改动。

- `PROJECT.md`　更新功能约束与变更记录。
- `USAGE.md`　更新选图、逐笔审核及时间核对说明。
- `clients/ios/Jizhang/Features/Bills/BillImageImportStore.swift`　runParse 允许单图多笔，隔离特殊项目与账户证据，performCommit 只记忆已确认选择。
- `clients/ios/Jizhang/Features/Bills/BillImageImportView.swift`　审核卡片支持补选账户，提示特殊记录和缺少日期。
- `clients/ios/Jizhang/Features/Bills/BillOCRLayoutFormatter.swift`　inferSourceHint 识别被切分的微信支付标题和含银行卡名称的凭证。
- `clients/ios/Jizhang/Features/Bills/PaymentCapture.swift`　validate、hasBillRow、hasPaymentResult 在本地检查列表与凭证，保留敏感信息拦截。
- `clients/ios/Jizhang/Features/My/PaymentCaptureSettingsView.swift`　说明快捷指令支持的页面与核对要求。
- `clients/ios/JizhangTests/BillImageImportStoreTests.swift`　验证付款入口、多笔审核和确认后记忆。
- `clients/ios/JizhangTests/BillOCRLayoutFormatterTests.swift`　补充来源判断回归。
- `packages/server/src/services/ai-bill-ocr-service.ts`　normalizeImageItems、reconcileWechatRows 按交易对应模型结果并查重。
- `packages/server/src/services/ai-provider-service.ts`　更新 bill-ocr 的列表与凭证提取约束。
- `packages/server/src/services/wechat-bill-ocr.ts`　wechatBillRows、listRows、voucher 按行和凭证提取金额、商户与本笔时间。
- `packages/server/test/ai-bill-ocr.test.ts`　补充识别、异常、上限和批量确认重放回归。

2027-01-02 续接后新增以下本地改动，未提交、推送或部署。远端 main 仍为 `04d2003`。

- `packages/server/src/services/wechat-bill-ocr.ts` 的 normalizeLine 处理分栏标题和时间右栏，listRows 关联本笔时间与状态，过滤失败、转账及已退款的负数，标记退款收入。wechatBillRows 区分明确排除和版面信息不足，避免模型误报补回已排除的记录。
- `clients/ios/Jizhang/Features/Bills/PaymentCapture.swift` 的 validate、hasBillRow、hasPaymentResult、hasSpecialPayment 区分申请退款按钮和实际状态，保留敏感拦截。`clients/ios/Jizhang/Features/Bills/BillImageImportStore.swift` 的 runParse 复用特殊记录检查。
- `packages/server/test/ai-bill-ocr.test.ts` 新增 5 项，`clients/ios/JizhangTests/BillImageImportStoreTests.swift` 新增 1 项。更新 `PROJECT.md`、`USAGE.md`。新增 `docs/ui-preview/payment-capture-samples/` 的 README.md、01-row.png、02-list.png、03-receipt.png、04-messages.png、05-failed.png、06-sensitive.png，含真机操作与预期结果。

## 3. 已运行验证与真实结果

- 按锁文件在临时副本运行 `corepack pnpm install --frozen-lockfile`，shared、server build、server typecheck 和 lint 通过。当前挂载依赖曾报 `Cannot find module @rollup/rollup-linux-x64-gnu`。临时联调脚本参与 lint 时有两项未使用导入，移除临时脚本后核对源码一致并已单独复跑通过。
- `corepack pnpm --filter @jizhang/shared test --maxWorkers=2 --minWorkers=1` 通过 565 项，server 同参数通过 104 个文件 2,086 项，包含识账 23 项和批量确认 4 项。
- Linux Swift 6.2.3 临时包 `swift test -j 3` 通过 15 项，`swift test -c release -j 2` 含临时 Swift 排版、Fastify、Swift 解码审核联调共通过 16 项。模拟识字框和模型响应，三张图得到 2、2、1 笔。251 个 Swift 文件常规及 DEBUG 语法解析通过，工程重建一致，色板 5 项通过。已清理本轮临时测试目录。
- `git ls-remote origin refs/heads/main` 与本地 HEAD 一致。GitHub Actions 后端验证 #34 success，iOS build and IPA #100 最新查询为 failure。推送默认不运行可选 XCTest 和模拟器截图。未部署或真机验收。

本次续接验证结果如下。

- GitHub 公开 API 核对 #100（运行 53274500134，构建任务 164982655828）已结束。任务 cancelled，步骤和工件为空。注释为 `The job was not acquired by Runner of type hosted even after multiple attempts` 及 `Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times.`。无 Xcode 错误可查。截至 09:27 UTC 无更新运行。容器无已登录 GitHub CLI 或可触发工作流的连接。
- 隔离副本 `corepack pnpm install --offline --frozen-lockfile`，shared 和 server 构建、server typecheck、lint 通过。`corepack pnpm --filter @jizhang/shared test --maxWorkers=2 --minWorkers=1` 和同参数的 @jizhang/server 通过 565 和 2,091 项（104 个文件，含识账 28 项、批量确认 4 项）。初次副本漏了 docs/migrations，报 `ENOENT: no such file or directory`，补齐原始 022-template-to-tag.sql 后单文件和全量均通过。最终 5 个代码及测试文件与验证副本逐字节一致，git diff --check 通过。
- Linux Swift 6.2.3 临时包 `swift test -j 3` 和 `swift test -c release -j 2` 各通过 38 项（36 项提取的非界面测试、2 项临时联调）。Tesseract 识别 6 张图，经 Swift 排版、Fastify、Swift 审核，模型模拟空列表。快捷指令前四张分别保留 1、2、1、2 笔，失败与敏感页本地拦截。相册前四张共 7 条，2 条跨图重复、1 条疑似退款。取消后临时 SQLite 账本为空，单选 30 元模拟丢失成功回执后同号重试仍仅 1 笔。临时副本和工具已清理。
- 251 个 Swift 文件经 swiftc -frontend -parse 和 -D DEBUG 解析，generate_project.py 重建一致，python3 -m unittest discover -s clients/ios/scripts -p 'test_*.py' 通过 34 项，verify_palette.py 通过 5 项。Linux 未验证 Apple Vision、Xcode、签名或真机。

## 4. 未完成事项与下一步第一条指令

1. 用 `git diff --ignore-cr-at-eol --stat`、`git status --short -- docs/ui-preview/payment-capture-samples` 和 `git ls-remote origin refs/heads/main` 确认新改动是否已推送。仅在用户授权后提交或推送上述 7 个文件及样图目录。保留工作区原有的 CRLF 差异及本地配置，不整体暂存。
2. 查包含这轮修复的新提交的 GitHub Actions。需手动运行 iOS build and IPA 并勾选「运行测试和模拟器截图」，按 PROJECT.md 第 4 节核验两份 IPA。重跑 #100 只验证旧版。需要发布时另确认范围，先服务端后 iOS，无数据库迁移。
3. 按 `docs/ui-preview/payment-capture-samples/README.md` 在独立测试账本用 iPhone 复验 Vision、快捷指令、相册、查重及确认重试。无需提供未脱敏原图。

## 5. 关键约束与已排雷结论

先读 PROJECT.md。原图在 iOS Vision 本机识字，识别文字经服务端发给配置的 AI。规则补充在服务端，仍需 AI 配置，未改成完全离线。敏感信息本机拦截，不能从支付渠道猜扣款账户，确认后才可写账。Linux 无 Xcode 及设备 Vision。容器有进程数限制，测试用 GOMAXPROCS=2 及上述 worker 上限。保留工作区原有改动，不提交交接文件、凭据或临时日志。
