# 1. 当前总目标与验收标准

完成 P1-09，让用户在微信或支付宝付款结果页运行「截屏 → 识别付款截图」快捷指令，直接核对并修改金额、商户、时间、分类和真实扣款账户，确认前不写账，重复触发或重试不重复入账，账号互相隔离，并在 Xcode 及 iPhone 上验证完整流程。

# 2. 已完成改动清单

本轮用户先要求修复收支日历，随后要求把自动记账计划记录在 PROJECT.md 并开始 P1-09。日历代码已完成，当前接续重点为自动记账。工作区未提交、未推送。

- `PROJECT.md` 第 2.2、5.0、5.2、6 节记录了日历、自动记账计划与实现现状。P1-09 未勾选，原生验收未完成。
- `clients/ios/Jizhang/App/PaymentCaptureIntent.swift` 新建 `PaymentCaptureIntent`。主 App 前台运行「识别付款截图」，接收单张 IntentFile，等待恢复登录并检查会话、开关、设备认证及重复请求，ImageIO 检查图像大小。快捷指令第一步由系统截屏，第二步才打开记账。
- `PaymentCaptureIntent` 的图片参数已从 iOS 18 专用的 `supportedContentTypes` 改为兼容最低 iOS 17 的 `supportedTypeIdentifiers: [UTType.image.identifier]`。GitHub iOS run 79 的原始错误已定位并修复。
- GitHub iOS run 80 进一步显示 App Intents 宏参数要求编译期字面量，已改为 `supportedTypeIdentifiers: ["public.image"]` 并移除不再需要的 `UniformTypeIdentifiers` 导入。
- `clients/ios/Jizhang/App/AppSession.swift` 新增 `shared` 和 `paymentCapture`，在注销、登录替换及会话结束时清除。 `clients/ios/Jizhang/App/JizhangApp.swift` 的 `MainTabView.queuePayment`、`recordingContent`、`recordingDidDismiss` 与 `presentWhenAvailable` 通过已有弹窗队列展示和释放审核页。 `clients/ios/Jizhang/Core/NativePresentationGate.swift` 增加 `NativePresentationTarget.payment` 和 `NativeRecordingSheet.payment`，绑定 API 身份及投递编号，原标签页保持不变。
- `clients/ios/Jizhang/Features/Bills/PaymentCapture.swift` 新建 `PaymentCapture`、`PaymentCaptureError` 和 `PaymentCapturePreferences`。本地检查常见非付款页面、敏感提示、转账和退款。以服务器及用户编号区分偏好，按支付来源和规范化备注匹配摘要，当前仅保存最近 100 条，关闭商户记忆时清除。
- `clients/ios/Jizhang/Features/Bills/BillImageImportStore.swift` 的 `setPaymentImage`、`startRecognition`、`runParse`、`previousChoice`、`applyPreviousChoice` 和 `performCommit` 复用 OCR、AI、查重及确认流程。只有回执校验通过才学习已确认普通支出的分类和账户。 `clients/ios/Jizhang/Features/Bills/BillImageImportView.swift` 一次接收截图并启动识别，增加账户选择和采用上次偏好的操作，保留手动选图回退。
- `clients/ios/Jizhang/Features/My/MyView.swift` 在 `ProfileSettingsView` 增加「自动记账」。新文件 `clients/ios/Jizhang/Features/My/PaymentCaptureSettingsView.swift` 提供默认关闭的两个选项、数据流说明及快捷指令配置步骤。 `clients/ios/Jizhang.xcodeproj/project.pbxproj` 已重新生成，新增三个 Swift 文件均在主应用目标中。
- `clients/ios/JizhangTests/BillImageImportStoreTests.swift` 增加误触、关闭、账户证据、超时重放、成功回执、清除记忆和跨用户隔离测试。 `clients/ios/JizhangTests/NativePresentationGateTests.swift` 增加投递去重、跨会话拒绝和 ImageIO 图片输入测试。 `docs/ui-preview/payment-capture.html`、`docs/ui-preview/payment-capture.png` 是设置和审核的静态示意图。
- 此前日历改动覆盖 `clients/ios/Jizhang/Features/My/LedgerStatisticsCalendar.swift` 的 `amountBadge`、`clients/ios/Jizhang/Features/My/LedgerStatisticsModels.swift` 的 `StatisticsCalendarAmount`、`clients/ios/JizhangTests/LedgerStatisticsTests.swift`、`docs/ui-preview/jizhang-statistics.html` 和 `docs/ui-preview/statistics-calendar.png`。取消「−支」「+收」回退，万元以下精确到分，万元起显示带单位约数。保留以上文件。

# 3. 已运行验证与真实结果

- 当前 Linux 容器的临时 Swift 6.2.3 工具链和 SwiftPM 测试包在 `/tmp/jz-calendar/`，不入库。仓库根运行 `bash /tmp/jz-calendar/queue.sh`，其内部调用 `./usr/bin/swift test -j 2`。最后 34 项、0 失败，包括 9 项图片识账、4 项 OCR 排版、1 项付款弹窗和 20 项统计。临时包仅抽取可移植部分，去掉 Combine 观察包装、Apple UI 及实际网络实现，使用 OpenSSL 适配 CryptoKit 的 SHA-256，模拟 OCR、解析和写入。早期临时包抽取时残留单独的 @MainActor 导致 `error: expected declaration`，已修复临时脚本。新容器未必保留临时包。
- `/tmp/jz-calendar/usr/bin/swiftc -frontend -parse -swift-version 5` 和加 `-D DEBUG` 检查全部 166 份 Swift 文件通过。 `python3 clients/ios/scripts/generate_project.py` 两次生成工程一致，`cmp` 通过。 `python3 clients/ios/scripts/verify_palette.py` 五项通过。相关文件 `git diff --check` 及新增文件空白、工程引用检查通过。
- Chromium 静态示意图在 320、375、820、860 像素无横向溢出。日历交互预览在 320、375、390、430、820、1360 像素浅深色、金额与选日检查通过。日历 20 项统计用例在上海、UTC、洛杉矶三个时区通过。
- 容器没有 Xcode、Apple SDK 或模拟器。以上语法及逻辑验证不包含原生类型检查、App Intents 元数据提取、ImageIO 原生测试、Vision、SwiftUI 真机效果、实际 AI 联调或签名构建。当前没有原生构建报错记录。没有提交、部署或触发远程工作流。
- GitHub iOS run 79（`52464627218`）曾在 Release 编译失败，原始错误为 `PaymentCaptureIntent.swift:15:6: error: 'init(title:description:default:supportedContentTypes:requestValueDialog:inputConnectionBehavior:)' is only available in iOS 18.0 or newer`。已修复为 `supportedTypeIdentifiers`，本地可移植测试和 166 份 Swift 语法解析再次通过，尚未重跑 macOS/Xcode。
- GitHub iOS run 80（`52468674960`）在修复后的参数表达式处失败，原始错误为 `PaymentCaptureIntent.swift:17:65: error: expect a compile-time constant literal`。已将 `UTType.image.identifier` 改为 `"public.image"`，尚未重跑 macOS/Xcode。

# 4. 未完成事项与下一步第一条指令

1. 先运行 `git status --short -- clients/ios PROJECT.md HANDOFF.md docs/ui-preview`，然后在 macOS / Xcode 26 重跑 `RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh`，确认 `PaymentCaptureIntent` 的 iOS 17 参数重载和编译期 UTI 字面量已经通过，再检查 App Intents 参数元数据、冷启动会话恢复、原生图片输入测试及弹窗队列。若仍为 Linux，不能把语法通过当作原生编译通过。
2. 在 iPhone 进入「我的 → 设置 → 自动记账」开启功能并配置 AI。系统快捷指令依次添加「截屏」「识别付款截图」，传入截屏结果，绑定轻点背面或操作按钮。用微信、支付宝各验证一次。重点验证锁屏、后台恢复、已有弹窗、连续触发、取消、模糊图片、缺少日期或账户、重复和退款、断网重试、401 与换账号。对照日历三位小数显示。完成后再更新 PROJECT.md 验收状态。
3. 第三阶段仅核对了 Apple 官方触发条件，未实现短信或钱包输入。先验证用户配置的「信息」和 Apple 钱包「交易」在真机能提供哪些字段，再考虑仅输入金额、时间和商户并跨来源查重。不要将整条短信交给 AI。普通微信、支付宝扫码付款不会直接触发 Apple 钱包的卡片轻触自动化。

# 5. 关键约束与已排雷结论

- 普通 iOS 应用无法直接监听微信、支付宝支付通知。组合快捷指令需手动配置，先截屏后打开应用，勿反转顺序。此次不依赖 App Group，不在应用内将截图写到文件或相册。关键词检查无法保证排除所有无关或敏感文字，截屏只针对付款结果。商户偏好目前按来源和备注精确匹配，不是可靠的独立商户编号。
- 原图本地 Vision，文字经现有解析接口交给配置的 AI。AI 只能生成待核对项，用户确认前不写账。金额整数分、时间毫秒、北京时间，沿用原幂等 operationId、APIClient.identity 和 ledgerRevision。不能根据微信或支付宝标志推断实际扣款账户。
- 工作区起始就有很多与本任务无关的修改及本地设置，禁止重置、暂存或误提交。新增 Swift 文件及预览尚未追踪，保留。HANDOFF.md 原为已跟踪的旧交接，本次按会话规则覆盖，不要顺手提交，旧内容可从 Git 读取。不要输出真实凭据或敏感数据，禁止修改启动器配置。遵守 AGENTS.md 的轮次上限。
