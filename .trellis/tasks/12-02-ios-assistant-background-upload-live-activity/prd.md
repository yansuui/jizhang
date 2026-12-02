# iOS AI 助手后台图片上传与灵动岛状态

## Goal

用户从 AI 助手提交账单图片后，即使切换应用或锁屏，iOS 仍尽力继续图片请求；灵动岛/锁屏实时活动展示安全、不含账务隐私的处理状态。识别只生成待确认草案，用户显式确认后才记账。

## Background and confirmed facts

- 现有 iOS 图片请求把 Base64 放进 JSON 请求体，经 ephemeral `URLSession.data(for:)` 发送；当前没有后台传输或 ActivityKit 实时活动。
- 服务端 `POST /api/v1/assistant/conversations/:id/messages` 在单个请求中上传图片、等待模型识别并返回消息；持久化附件元数据，不持久化原图字节。`clientRequestId` 用于重复提交去重。
- iOS 工程目标版本为 iOS 17，已有 WidgetKit extension；`Shared/` Swift 源码由 `clients/ios/scripts/generate_project.py` 同时编入 app 与 widget extension。
- 后台 URLSession 上传必须使用文件作为 request body。iOS 可在系统终止 app 进程时恢复后台任务；用户从多任务界面强制退出会取消传输且不自动重启 app。
- Apple 文档规定 Widget/Live Activity 内容更新动画最长 2 秒，不保证应用挂起期间本地定时器或无限循环动画持续运行。Live Activity 状态由 ActivityKit app 更新或 ActivityKit push 更新；本方案不接 push。
- 后台 URLSession 可继续传输，但不保证 app 挂起期间持续收到上传百分比回调。灵动岛只在支持的 iPhone 上出现；Live Activity 可能由用户或系统关闭/禁用。
- Windows 主机无 Swift/Xcode；原生 XCTest/设备编译需用现有 GitHub macOS workflow 验证，真实后台传输与 Dynamic Island 外观另需真机验收。

## Requirements

- R1 — iOS-only background upload: 用稳定标识的后台 URLSession 发送现有 assistant image JSON 请求，先将完整 body 写入受保护临时文件；保持现有 HTTPS 初始同源地址、Cookie、CSRF header 和 `clientRequestId` 契约；返回检查同源/原路由，TLS challenge 限定原 host/port。后台系统自动重定向的限制见下方平台例外，不修改服务端/API。
- R2 — lifecycle and idempotency: app 启动/后台事件重入时重连相同 session、映射现存 upload task，并将结果归属到原 account/conversation；不得因进程重启自动重复调用模型。网络结果不确定时保留原请求身份供核对/显式重试。
- R3 — Live Activity: 复用现有 WidgetKit extension 添加 ActivityKit ActivityConfiguration，显示准备中、上传中、识别中、待核对或失败等通用状态。阶段变化时播放不超过 2 秒的过渡；不实现永久循环动画。用户禁用、系统不支持或活动关闭时上传流程照常工作。
- R4 — privacy and cleanup: Live Activity 不出现账单图片、金额、商户、备注、账户、凭证或请求 ID。临时 body 使用 iOS 文件保护并排除备份；终态、取消、退出登录或账户/服务端切换后按所有权清理文件、任务及活动。迟到回调不能更新新账户。
- R5 — ledger boundary: 图片识别只生成现有 `transaction.create` 待确认草案；用户确认前账本不能变化。

## Scope

- 修改范围：`clients/ios`、iOS 功能目录/契约文档和本任务记录。
- 支持范围：应用退后台、锁屏及 iOS 为后台 URLSession 恢复 app 进程处理任务；受系统调度、网络和设备状态影响，不承诺固定完成时间。
- Force-quit 边界：用户强制退出时系统会取消传输，不保证完成或自动重启；下次手动打开应用后可核对原请求身份并决定是否重试。
- 不做服务端持久任务队列、API 改动、ActivityKit APNs push 更新或生产部署。应用挂起时识别阶段活动可能保持最后一个已更新状态；系统交回后台任务事件后再更新结果。
- 动效按“阶段状态发生变化时短暂过渡”实现，最长 2 秒；不依靠定时刷新伪造实际上传进度。Always-On 显示或系统节能时动画可能不播放。

## Acceptance Criteria

- [ ] 单张规范化图片通过 file-backed background URLSession POST，以原 JSON 字段、Cookie、CSRF、初始同源地址和原路由响应检查完成传输；后台不重定向保证受下方平台例外限制；接收 body 与原前台请求契约一致。
- [ ] iOS 系统结束 app 进程后按同一 session identifier 重连并处理 background events completion handler；任务恢复不会创建第二个模型请求。
- [ ] ActivityKit 在可用时显示安全的上传/识别/待核对/失败阶段；阶段更新产生不超过 2 秒的过渡动画，之后稳定展示当前状态。活动不可用或被关闭时上传仍可用。
- [ ] logout、401/session 结束、账户或服务端替换、终态及显式取消不会泄漏图片或让旧回调更新新 owner。
- [ ] 所有图片结果仍是待确认草案，未确认前账本不变。
- [ ] 针对性 XCTest、项目生成、GitHub macOS iOS workflow 的 XCTest、arm64 device build 和 IPA 打包通过；真实后台/锁屏/强制退出/Activity 权限与设备 Dynamic Island 验收单独记录。

## Platform exception discovered during implementation

Apple's background session automatically follows redirects and does not call the normal redirect delegate. The original no-redirect promise cannot be carried over using a public iOS switch. The implementation preserves the initial same-origin request, checks final origin/path/MIME/size and limits delivered TLS challenges to the staged HTTPS host/port. These checks must not be described as preventing every redirected send while the app is absent. The current endpoint/reverse proxy must return directly; no server/proxy settings are changed here. The strict no-redirect acceptance item remains a documented platform exception rather than a claimed pass; source/platform documentation is in the research note.

## Out of scope

- Android、鸿蒙、Web、服务端/API 改动、APNs 配置/远程 Live Activity 更新或生产部署。
- 用户强制退出后继续或自动恢复上传。
- Dynamic Island/锁屏展示账务敏感信息、图片预览、自动确认或自动记账。
- 无限循环动效、保证后台实时百分比刷新，或保证服务器/模型在固定时限内完成。
- 未经真机验证宣称已实现系统后台可靠性或设备显示效果。
