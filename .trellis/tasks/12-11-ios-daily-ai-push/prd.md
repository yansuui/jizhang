# iOS 每日复盘提醒直达助手结果

## Goal

复用当前 App 的“每日复盘提醒”：用户点击通知后，自动进入 AI 助手并打开对应账本日期的复盘对话；已有结果直接显示，首次请求自动生成并在同一对话展示，不需要用户另行输入复盘问题。

## Background / Confirmed Facts

- 用户于 2026-12-11 澄清：现有每日复盘提醒点击后跳转助手、显示对应结果即可。此前“服务端无人生成 + 远程推送”的理解不再适用。
- 现有通知代理会把默认点击交给 `DailyReminderStore`，前台通知展示不触发推理。证据：`clients/ios/Jizhang/Core/NativeNotificationDelegate.swift:17-31`。
- `DailyReminderStore` 已按账号与通知实际送达日期持久化请求，并冻结 `Asia/Shanghai` 账本日期；重复点击恢复同一 conversation/request。证据：`clients/ios/Jizhang/Core/DailyReminderStore.swift:130-192`、`clients/ios/Jizhang/Core/DailyReminderModels.swift:113-154`。
- App 已排队等待原生界面可呈现，再切换助手 tab。证据：`clients/ios/Jizhang/App/JizhangApp.swift:235-283`。
- 日复盘调用已有 `AssistantStore.launchDailyReview` 和 `/workspace/daily-review`；请求只读，已有生成通过 GET 核对，不重新 POST。证据：`clients/ios/Jizhang/Features/Assistant/AssistantStore.swift:364-454`。
- 当前 launch task 与 `navigationDestination(item:)` 都附着在助手列表，而助手 chat 在其后被 push；需补验证“已在其他对话、重复提醒、迟到返回”时仍能直达对应结果，不能仅以已切换 tab 作为结果已出现。证据：`clients/ios/Jizhang/Features/Assistant/AssistantView.swift:25-38,121-132,283-289`、`clients/ios/Jizhang/App/JizhangApp.swift:125-151,269-284`。这是待回归验证的导航生命周期风险，尚无真机失败重现证据。
- 现有测试已覆盖冻结请求、只读端点、不同日期排队、账号隔离和不确定恢复；缺少完整提醒到当前导航目的地/结果的覆盖。证据：`clients/ios/JizhangTests/AssistantWorkspaceTests.swift:199-224,293-318,407-450`、`clients/ios/JizhangTests/DailyReminderTests.swift:143-247`。

## Requirements

- R1：保留当前每日提醒开关、时间与系统权限流程，仅完善通知点击到助手结果的 iOS 链路。
- R2：点击后自动切换 AI 助手并打开该次提醒对应日期的复盘对话，而非停留在对话列表、旧对话或需要再输入问题。
- R3：首次有明确点击授权时复用现有只读日复盘请求生成回答；生成中有可见进度/状态，完成后展示已有每日复盘事实卡和 AI 回答。
- R4：重复点击或已有结果只核对/打开原对话，不重复发起模型生成。断网/发送结果不确定时保留原 request identity，并提供现有明确恢复/重试路径。
- R5：所有路由和返回结果保持账号、API identity、日期和 presentation ownership；旧账号/旧点击的迟到结果不能抢占用户后来打开的对话或新提醒。
- R6：通知延迟到次日点击仍按送达对应账本日期复盘；现有开机/前台刷新/通知展示不自动调用 AI 的边界不变。

## Acceptance Criteria

- AC1（R1-R3）：从首页、账单或助手的另一个对话点击每日复盘提醒后，自动打开对应复盘对话；无需二次点击列表或输入提示词。
- AC2（R3）：生成中可辨认正在处理复盘；完成后显示该日期的真实收支/分类等事实与 AI 总结，不修改账务。
- AC3（R4）：同一通知多次点击、已生成结果重开仅显示同一对话/结果；测试断言不会产生重复模型 POST。
- AC4（R5）：多个日期快速点击和旧响应迟到时，不把 A 的结果误导航到 B；切换账号后拒绝旧 launch。
- AC5（R4,R6）：次日点击显示原提醒日期；断网/未配置 AI/服务端不支持有明确错误或恢复状态，不伪造零消费/成功。
- AC6（R1,R6）：既有提醒设置、原生弹窗队列与普通助手聊天不回归；启动或仅收到通知仍零新增推理。

## Key Decisions

- 仅修改 `clients/ios` 及本任务/必要 iOS 规范记录；服务端日复盘端点直接复用，不改 Android 或服务端。
- 不新增通知渠道、日期选择器、独立日报系统、服务端定时任务或新账务算法。
- 结果仍放在现有 AI 助手对话；通知本身保持既有不展示私密账本金额的行为。
- 用户随后明确要求推送 GitHub 并构建 IPA，授权提交本任务已批准改动、正常推送现有仓库、运行现有 macOS iOS CI 并下载核验 IPA；不包含生产部署或手机安装。

## Out of Scope

- Bark、APNs、付费开发者账号/签名改造，或无需点击的远程 AI 推送。
- 修改提醒默认时间、额外手动“立即复盘”入口、自动确认 AI 草案、其他界面重构。
- 生产部署、实际账本/Provider 调用、真实通知发送和手机安装仍不在本任务授权内；GitHub 提交/推送、现有 iOS CI 与 IPA 下载已由用户后续明确授权。

## Risks / Validation Boundary

- 需先以回归验证明确实际导航缺口；若现有路径已经满足某项需求，保留它而非重写。
- Windows 本机不能运行 Xcode/XCTest；可做本地项目/静态检查，macOS 编译和已签名 iPhone 的通知点击、冷启动、锁屏验收分别记录，不能用源码或 mock 冒充设备成功。

## Artifact Status

用户批准实施后，又明确要求推送 GitHub 构建 IPA。源码 `2e0a64f3e4e10a81eb08acd5174391b07636e358` 已推送；iOS run `48727398539` / build 50 成功，307 XCTest 零失败（新增10条全通过），Release app/widget 编译成功。IPA 已下载，提交/校验和/ZIP/plist/arm64 与版本核验通过，模拟器重复提醒结果截图已审阅；状态 `READY_FOR_LOCAL_INSTALL`。详见 `verification.md`。仅完成实现、原生 CI 和包交付，未安装手机、未发送真实通知/调用真实 Provider，也未部署或触碰生产数据。
