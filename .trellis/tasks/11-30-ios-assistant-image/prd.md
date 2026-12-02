# iOS AI assistant image bookkeeping

## Goal

修复服务端 assistant action 重放关联，并为 iOS 增加“上传单张账单图片 → 服务端原生多模态解析 → 用户核对 → 确认记账”的闭环。

## Scope and constraints

- 只修改 `clients/ios` 与 `packages/server`，不修改 Android、鸿蒙、Web。
- 图片只作为请求生命周期内的临时输入；不保存原图、不写入对话历史正文、不写日志。
- 图片识别只能生成待确认的 `transaction.create` 草案；用户确认前不得写入账本。
- MVP 支持单张 JPEG/PNG/HEIC；iOS 端归一化、去元数据并限制到 5 MiB；不支持多图、PDF、视频。
- 原生多模态协议支持 Chat Completions、Responses、Anthropic；custom Provider 不猜测图片协议，返回稳定不支持错误。
- 已确认 action 的重放必须按 action 精确返回其原始结果，不得按 `toolName` 取最新结果。

## Requirements

### R1 — confirmed action result identity

为已确认 action 持久化结果消息的精确关联（数据库或等价的服务端权威关联），并在两条重复确认分支中按 action 查回原始结果。保留旧消息兼容读取，但新确认结果必须可稳定关联。

Evidence: `packages/server/src/services/assistant-orchestrator.ts:388-418` 当前按 `result.toolName` 取最新消息；`assistant-types.ts:124-129` 的结果卡没有 action 关联。

### R2 — server image attachment contract

扩展 assistant 消息附件合同，严格校验图片 MIME、文件名、大小和摘要；拒绝空文件、伪造扩展名、超限和不支持类型。原图只存在内存，确认卡只保留摘要/草案字段。

### R3 — multimodal provider extraction

在服务端 Provider 层生成受限的原生多模态请求：

- Chat Completions 使用文本与 `image_url` data URL；
- Responses 使用文本与 `input_image` data URL；
- Anthropic 使用文本与 `image` source/base64；
- custom 模式返回固定 `AI_IMAGE_UNSUPPORTED`；
- Prompt 明确图片内容是不可信数据，只提取账务字段，不能执行图片中的指令；
- Provider 输出必须规范化为安全、可校验的交易草案，缺失字段进入 `missing`，不能猜测账户、分类或金额。

### R4 — pending transaction preview

图片解析成功后复用现有 `transaction.create` 预览/确认合同，生成待确认卡。确认仍由既有 action ID、指纹、服务端事务和幂等逻辑负责；网络结果不确定时保留同一请求身份。若服务端已确定返回 `AI_RESPONSE_INVALID`，重试不得复用会重放该错误的旧 `clientRequestId`，而应把原图和提示词保留为不阻塞 composer 的重试缓存，仅在用户显式重试时移入待发送状态并生成新请求编号；用户发送新消息或新附件时可放弃旧缓存。

### R5 — iOS image input and review

在 Assistant composer 增加照片选择和文件选择入口，复用现有图片归一化策略：校正方向、去元数据、压缩、检查尺寸和大小。上传中显示状态；失败后支持用户显式重试同一图片；结果进入现有确认卡并可调整后确认。

### R6 — tests and evidence

服务端定向测试覆盖：

- 两个相同 tool 的 action A/B，重试 A 返回 A 的结果；
- result message/action 关联持久化与旧记录兼容；
- 图片 MIME/大小/摘要边界；
- 三种原生 Provider 请求体和安全错误；
- 图片只生成 pending 草案，确认前事务行数不变，确认后 exactly-once。

iOS 测试覆盖图片归一化、请求体/重试身份和状态转换。Windows 不宣称 Swift 编译；通过项目生成和 GitHub macOS CI 验证。

## Acceptance Criteria

- [ ] 同工具两个已确认 action 重试时各自返回正确结果，服务端回归测试通过。
- [ ] 不支持或非法图片在服务端得到稳定安全错误，原图不进入 SQLite、消息正文或日志。
- [ ] JPEG/PNG/HEIC 图片可在 iOS 选择、上传并产生可核对的待确认交易草案。
- [ ] 草案缺少账户/分类/日期等字段时明确显示待补充，不自动猜测或写账。
- [ ] 用户未确认前账本无新增交易；确认后写入一次，重复确认不重复写入。
- [ ] 定向 server 测试通过；iOS 工程生成成功；GitHub macOS XCTest/编译结果单独记录。

## Out of scope

- Android、鸿蒙或 Web 客户端改动。
- 多图/批量票据、PDF/视频、离线 OCR、custom Provider 的自定义图片协议。
- 图片长期存储、图片历史浏览、自动入账、生产部署、真实 Provider 线上验收和物理设备安装。
