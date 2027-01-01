# P2-08 家庭共享账本接口、权限与隔离

**服务端已接入共享路由，尚未部署。iOS 仅在 Debug 构建提供验收入口。** 工作区包含独立空间、定向邀请、成员管理、普通收支、回执、审计、限定 CSV 和完整备份恢复。正式版入口关闭。第 5 节说明在线选择和失效清理，另有[固定示例交互预览](ui-preview/family-ledger.html)。验证范围见第 7 节，进度见 [PROJECT.md](../PROJECT.md#parallel-work)，账号与维护流程见[多账号说明](MULTIUSER.md)。

**共享从一本空账开始。** 例如甲邀请乙做记账成员，乙接受后可以查看这本共享账的全部历史。乙记一笔 12.34 元支出，只减少共享账户 1,234 分。甲、乙各自的流水、预算和账户余额都不变。乙退出后这笔支出保留，乙的旧请求、回执和邀请都不能再用。

## 1. 角色与数据范围

每次授权只覆盖一个空间。注册管理员在家庭空间没有默认权限，同一账号可以在不同空间拥有不同角色。所有成员都应在接受邀请前看到空间名称、角色、历史可见范围、谁能导出和退出后的记录保留规则。

| 能力 | 所有者 owner | 记账成员 editor | 只读成员 viewer | 待接受、已退出或已移除 |
|---|---|---|---|---|
| 查看共享账户、分类、已入账收支及汇总 | 可以 | 可以 | 可以 | 禁止 |
| 确认新增普通收入或支出 | 可以 | 可以 | 禁止 | 禁止 |
| 核对本人本次授权下的写入回执 | 可以 | 可以 | 禁止 | 禁止 |
| 更正或软删除共享记录，保留变更历史 | 可以 | 禁止 | 禁止 | 禁止 |
| 管理成员、角色、邀请、发起或取消转让、归档 | 可以 | 禁止 | 禁止 | 禁止 |
| 接受或拒绝所有权转让 | 无 | 仅限指定接收人 | 仅限指定接收人 | 禁止 |
| 读取空间审计、导出限定列的共享 CSV | 可以 | 禁止 | 禁止 | 禁止 |
| 自行退出 | 先转让或独自归档 | 可以 | 可以 | 无成员关系 |
| 通过共享入口读取任一私账、调用个人 AI、下载库文件 | 禁止 | 禁止 | 禁止 | 禁止 |

- 待接受者只能预览和处理发给自己的邀请。只读成员可以退出，不能通过批量、导入、回收站、历史回执或离线接口写账。
- 共享记录对全体有效成员可见，含共享备注。只有所有者能读取成员列表，成员以用户编号、授权编号和角色标识，不返回登录名或其他空间的成员关系。客户端新建、修改前须明确展示目标空间。
- 分类与账户从公共预置数据初始化。仅允许本库有效的普通收支与末级分类。金额为安全整数分，日期为毫秒，统计按北京时间。复用服务端账务校验与余额派生，禁止跨库关联、自动分摊个人资金或将共享金额叠加到个人总览。首版不开放工资、退款、转账、周期任务、附件、导入、AI 或跨账搬运。

## 2. 独立存储与路由

| 边界 | 处理方式 |
|---|---|
| 身份库 `auth.db` | 保留 `users`、`sessions`、注册 `invitations` 和 `ledger_bindings`。增加空间目录、创建进度和按账号查找候选空间的索引。索引仅用于定位，不能凭它读账 |
| 私账 | 原始账号继续用 `jizhang.db`，其他账号继续用 `users/<userId>/jizhang.db`。沿用 `IdentityStore.getLedger(userId)`。创建或加入家庭时不改绑定，不复制任何私账内容 |
| 共享账 | 每个空间独立使用 `spaces/<spaceId>/jizhang.db`。空间元数据、当前成员、邀请、审计、操作回执和账务在同一 SQLite 文件中。服务端生成不可复用的 UUID，不接收客户端路径 |
| [共享连接池](../packages/server/src/spaces/context.ts) | `SpacePool` 按空间编号缓存连接，默认上限 16，只淘汰空闲连接。逐项发现空间时用完即释放。空间内请求在处理和响应均结束后释放。连接不保存操作人、角色或授权 |

**建立与恢复目录**　身份库迁移 002 增加 `space_directory` 和 `space_candidates`。内部 [SpaceStore.create](../packages/server/src/spaces/store.ts) 要求启用的账号、操作 UUID 和去掉首尾空白的非空名称，名称最多 64 个 UTF-16 码元，不允许控制字符或未配对的代理码元。先提交 `creating` 记录，再在独立文件的同一 IMMEDIATE 事务内执行普通账本迁移和预置、建立[空间表](../packages/server/src/spaces/ledger.ts)、生成首位所有者授权并追加创建审计。核验后才将目录与候选索引一起发布为 `ready`。同一创建者、操作和名称仅在原所有者授权仍有效时返回同一编号。

启动或重试时，只有创建中的记录允许新建文件或重新初始化空库。已有内容必须匹配空间编号、名称、创建者、时间、操作和迁移记录。库文件缺失、错配或所有权异常时拒绝启动，保留原文件和目录记录供维护核对。不得将其他库、旧快照或临时空库直接放到缺失的路径。私账初始化也会拒绝误放的空间库。

**跨库一致性**　成员、邀请及空间状态的变更通过触发器在同一事务递增 `space_meta.index_revision`。创建发布、成员操作提交后和启动恢复时，`syncIndex` 按 `space_directory.indexed_revision` 核对并更新候选索引。两个 SQLite 文件分别提交，索引更新失败时空间操作可能已生效。索引滞后可能暂时漏列新成员或邀请。列表逐项回空间库核对，旧索引不能用来读取空间名称或摘要。

**注册位置**　[app.ts](../packages/server/src/app.ts) 仅在启用 `IdentityStore` 时通过 `authModule.extraRoutes` 注册[共享路由](../packages/server/src/routes/spaces.ts)，沿用会话与 CSRF 校验。`ledgerScope` 标记列表和创建为 `identity`，空间内路由为 `space`。[registerTenantHooks](../packages/server/src/tenancy/context.ts) 仅为 `personal` 路由租用私账。共享请求不回退到私账或旧版单库。会话不保存“当前账本”，两台设备可同时打开不同账本。

## 3. 成员生命周期

1. **创建**　启用状态的已注册账号显式创建空间，成为唯一所有者。每个空间每人至多一个有效成员关系。每次加入或改变角色均生成全新随机 `grantId`，代表本次授权。它只用于比对版本，不能代替登录。任一角色都不能自行升级。
2. **定向邀请**　接收人自行提供当前服务器的账号编号。所有者指定接收人和角色，默认只读，只能选 editor 或 viewer。不能邀请自己或已有成员。每个空间内同一接收人最多有一份待处理邀请。发新邀请前在同一事务将已到期的旧邀请标为过期，释放待处理名额。仅在站内向指定账号显示邀请，不提供账号搜索。注册邀请码只负责建个人账号，与共享邀请完全分开。
3. **接受或失效**　邀请有效期 7 天，到期毫秒即失效。接收人明确确认后，在一个 IMMEDIATE 事务内复核空间状态、接收人、发起者仍为有效所有者且授权未变、有效期、未处理状态和无成员关系。满足条件时将邀请标为已接受，按原定角色写入新授权及审计。拒绝、撤回、过期和已接受均为终态。并发接受与撤回仅一方成功。加入响应丢失先读取本人空间列表。
4. **改权、退出和移除**　管理请求必须同时匹配操作者当前授权和目标原授权。改权替换目标授权，退出或移除删除当前授权。关闭相关未决邀请和转让，追加事件，保留历史收支与审计。无权删除他人的私账，也不联动注销登录。重新加入须新邀请，角色即使相同也不能复用旧授权。
5. **转让与归档**　只有当前所有者可向现有成员提出转让。仅指定接收人能凭未决转让编号确认或拒绝，不授予常规管理权限。确认时同事务校验双方原授权、撤销旧邀请，原所有者降为记账成员，接收人成为所有者，双方授权同时更新。数据库约束至多一位所有者，活跃空间提交时还须核实恰好一位。所有者不能直接退出或把自己降级。仅剩本人时可二次确认归档，归档保留数据并关闭所有在线入口。
6. **账号停用**　[身份库触发器](../packages/server/src/identity/schema.ts) 在账号停用时清除该账号会话，记录待撤权标记。服务启动或下次共享请求时逐库撤销相关授权、邀请和转让。处理完前禁止重新启用，重新启用也不续权。停用所有者会冻结该空间并撤销全体成员授权。注册管理员不能接管。

## 4. 请求、回执和审计

所有请求都需要登录。写请求（含 DELETE）须带 `X-Requested-With: fetch`，在 JSON 正文中传入 UUID `operationId` 和当前账号 `expectedUserId`，不接受查询参数。操作人由服务端会话确定。客户端重试时须保留原账号、空间、授权和请求内容。

| 空间发现与创建 | 约定 |
|---|---|
| `GET /api/v1/spaces` | 无参数。返回 `userId`、`spaces` 和 `invitations`。每个空间含 `spaceId`、`name`、`role`、`grantId` 及发给本人的待决 `transferId`（可空）。邀请含空间编号、名称、角色、`invitationId` 与 `expiresAt` |
| `POST /api/v1/spaces` | 另传 `name`，成功返回 201、用户编号和新空间的所有者信息。名称不能包含首尾空白或空字符 |

以下路径均以 `/api/v1/spaces/:spaceId` 为前缀。GET 的查询参数须含 `grantId`。写请求正文另须含与路径一致的 `spaceId` 和本人当前 `grantId`。接收人接受或拒绝加入空间的邀请时，省略 `grantId`。路径中的成员、邀请、账单编号须与正文中的相应字段一致。

| [成员与邀请](../packages/server/src/spaces/membership.ts) | 权限与附加字段 |
|---|---|
| `GET /members` | 所有者查看 `members`、未到期的 `invitations` 和待决 `transfer`（可空） |
| `POST /invitations` | 所有者传 `recipientId` 和可选 `role`，默认 `viewer`。成功返回 201、邀请编号、角色和到期毫秒 |
| `POST /invitations/:id/actions` | 传 `invitationId` 与 `action`。接收人选 `accept` 或 `decline`，所有者选 `revoke` |
| `POST /members/:id/actions` | 所有者传 `memberId`、目标原授权 `targetGrantId` 和 `action`。`action=role` 另传新 `role`，`remove` 移除成员，`transfer` 发起转让并返回 `transferId` |
| `POST /actions` | `action` 可为普通成员的 `leave` 或仅剩所有者时的 `archive`（另传 `confirm=true`）。处理转让须传 `transferId`，所有者用 `cancel-transfer`，指定接收人用 `accept-transfer` 或 `decline-transfer` |

| [账务](../packages/server/src/spaces/transactions.ts)与[审计、导出](../packages/server/src/spaces/exports.ts) | 权限与附加字段 |
|---|---|
| `GET /accounts`、`GET /categories` | 成员读取共享账户及派生余额（含 `totalBalanceCents` 和 `revision`）、可选普通收支末级分类 |
| `GET /transactions` | 成员可成对传入毫秒 `from`、`to`，筛选 `[from,to)`。按日期倒序、编号升序分页。返回 `items`、`total`、`limit`、`nextCursor`、`revision`，`summary` 汇总整个筛选范围的收入、支出和结余 |
| `POST /transactions` | 所有者或记账成员传 `type`（0 支出、1 收入）、`accountId`、`categoryId`、正安全整数分 `amountCents`、毫秒 `date` 和字符串 `note`。成功返回 201 和账单，含 `id`、`updatedAt` |
| `PATCH /transactions/:id`、`DELETE /transactions/:id` | 仅所有者，均须传 `transactionId` 和原单 `expectedUpdatedAt`。更正还须传完整账单字段。成功均返回 200，软删除结果含 `id` 和 `deleted=true` |
| `GET /operations/:id` | 所有者或记账成员按操作 UUID 查询本人本次授权下的账务回执，含首次成功时的状态码和响应 |
| `GET /audit`、`POST /exports` | 所有者按事件序号倒序分页核对审计，或按第 6 节确认并导出共享 CSV |

**余额和流水的一致性**　共享账户与收支响应各自携带在读取快照内取得的 `revision`。这是绑定用户、空间、授权和最近一次账务事件的不透明字符串，仅比较是否相等。新建、更正和软删除会改变版本，重放、导出和无关成员变化不会改变本人的版本。客户端读取余额和收支首页期间若有其他成员记账，只重读一次余额。仍不一致时清空页面并提示重读，禁止拼接不同版本的续页。版本不能代替授权、游标或更正所需的 `expectedUpdatedAt`。先升级服务端，旧客户端可忽略新增字段。缺少版本的旧服务端无法供本版客户端核对共享收支。

收支与审计每页最多 50 条。续页将上一页的 `nextCursor` 作为 `cursor` 传入，保留原筛选，`nextCursor=null` 即结束。游标绑定空间、用户、授权、查询范围与数据版本，每页重新授权。遇到 `409 SPACE_PAGE_CHANGED` 须从第一页重取。

### 写入与撤权如何排序

1. 进入共享库的 SQLite IMMEDIATE 事务后，复核会话、库内空间编号、状态、当前成员、授权编号和动作权限。成员变更与写账竞争同一个写锁。读操作在同一快照检查权限并读取数据。
2. 通过授权后才调用 [runFinancialOperation](../packages/server/src/services/financial-operation-store.ts)。同一操作人、授权、方法、资源及请求内容重放原结果。仅首次执行核对账单版本与引用，账单、操作审计和回执同事务提交，任何一步失败全部回滚。
3. 同空间的创建、成员操作、账务与导出共用审计中的唯一操作编号。复用编号表达其他请求时返回 `409 SPACE_OPERATION_MISMATCH`。不同空间和私账的编号独立。查询账务回执先按操作人和当前授权核对审计归属，再读取原回执。
4. 撤权先提交时，旧提交和旧回执重放均被拒绝。写账先提交时保留一次账务事实，撤权后无法再取其回执。长任务交付前重查，已发送的字节无法收回。

**非账务操作**　创建按创建者和操作编号核对原名称与初始所有者授权。成员操作在 `space_operations` 保存请求指纹和最小结果，先查当前权限再核对重试。接收人只能处理仍有效的待决邀请，重复接受不会再次返回授权。接受邀请、退出、转让或归档后响应丢失，应先重读 `GET /api/v1/spaces`。导出重试只返回状态与范围等元数据。

**错误处理**　参数无效返回 400，会话失效 401，CSRF 失败或角色无权执行动作 403。非成员、空间不可见、邀请或回执不可见返回 404。账号、空间、授权变化分别返回 409 和 `SPACE_USER_CHANGED`、`SPACE_CHANGED`、`SPACE_GRANT_CHANGED`，业务版本冲突用 `SPACE_CONFLICT`。连接池忙或共享存储不可用时返回 503，禁止改写到私账。

**审计**　`space_audit` 只追加事件，记录序号、服务端毫秒时间、事件与目标编号，按需记录操作人、授权、角色和操作编号。覆盖创建、邀请处理、成员变化、转让、归档、写账、导出、停用与恢复。成功事件与变更同事务提交，重放不新增事件。审计不含会话、AI 内容、账单备注、请求正文或导出文件。账务回执另存原响应。

## 5. 客户端切换与撤权后的清理

**共享仅在线使用。** 已登录且有稳定账号编号时，可在 Debug 构建从「首页头像 → 我的 → 账本工具 → 家庭共享账本」进入全屏选择页。正式版不显示入口。创建、接受邀请和重新联网只更新列表，由用户明确选择。名称可以重复，列表、邀请、账单核对、成员和导出页面均显示空间编号。点「返回个人账本」关闭共享页面。个人深链也会先关闭共享内容。

[FamilySession](../clients/ios/Jizhang/Features/Family/FamilySession.swift) 随 API 客户端管理。现有 `AppSession.restore` 可用本机身份进入私账，不能据此解锁共享数据。共享必须先在线获取当前成员资格。切换页面的会话范围包含服务器、稳定用户编号、`APIClient.identity`、空间编号、授权编号及每次进入重新生成的页面代次。

| 触发条件 | 立即执行 | 恢复条件 |
|---|---|---|
| 切换空间、账号或服务器，退出或被移除 | 先遮盖页面并使旧代次失效。取消请求、订阅、导出和弹窗，清除内存中的账单、金额、选项、表单、分页与临时文件 | 重新在线取列表并明确选账。A → B → A 的旧成功与错误回调均丢弃 |
| 进入后台、锁屏、断网、授权刷新失败 | 遮盖并释放共享内容。前台每轮间隔 15 秒复核。使用连续时钟从请求发起时计时，最久 30 秒且不超过本地会话有效期，过期即锁定。所有操作仍逐次由服务端检查 | 回前台或网络恢复后重新授权，期间不展示旧快照 |
| 降权、授权编号变化、空间不可见 | 终止本次共享操作，丢弃旧授权和未提交内容。回执不可见时保留结果未知提示，不据此判断尚未入账 | 新权限生效后重取页面。私账会话继续有效。401 走原登出流程 |
| 响应丢失、遗留离线请求、旧版服务端 | 响应不明只在原范围查询回执。客户端没有共享离线队列。发现接口缺失时关闭共享内容并提示升级 | 不自动重发，不改授权、不切换至私账接口。重启后先核对已入账记录，再由用户决定是否新建 |

- [共享收支](../clients/ios/Jizhang/Features/Family/FamilyBillStore.swift)在确认前核对目标、金额、时间、账户、分类和备注，更正与删除需核对原单。每份记账授权同时只允许一个待核对操作。中断时只在原登录进程的内存保留查询所需编号、方法、原版本与字段校验值，不保留可重发的请求。重新选择同一授权后，用户可点「查询回执」。404 会复核授权并提示核对最新记录，不能视为写入失败。撤权、登出或重启后无旧回执查询入口。
- [成员操作](../clients/ios/Jizhang/Features/Family/FamilyMemberStore.swift)核对目标原授权，确认后重读名单。接受或拒绝转让、退出和归档后回到账本列表。所有者可从[审计与导出](../clients/ios/Jizhang/Features/Family/FamilyExportStore.swift)核对操作记录。
- 共享内容不进入 `LedgerOfflineBills`、`LedgerTransferMutation`、记账模板、商户建议、退款置顶、个人 AI 对话、图片上传、快捷指令、通知或 `LedgerWidgetSync` 的 App Group 快照。个人草稿与待核对请求继续保留在自己的范围。切换时不得将个人同步任务指向共享库，也不得误删个人文件。
- 共享请求使用无持久缓存的传输，响应带 `no-store`。清理覆盖深链和导航栈、列表与详情、临时分享文件以及进行中的回调。写入成功只刷新当前空间，个人 `ledgerRevision` 与小组件不接收共享金额。设备离线时无法即时获知远程撤权，因此不能承诺远程抹除，离线锁定与服务端拒绝旧提交需分别验证。

## 6. 导出、备份和恢复

**个人导出**　[现有导出与备份路由](../packages/server/src/routes/portability.ts) 固定使用本人私账。个人 SQLite 快照可能包含本人的加密 AI 配置，绝不通过家庭入口提供。任何共享角色都不能调用他人的私账服务。

**共享导出**　仅所有者可 `POST /api/v1/spaces/:spaceId/exports`。除通用写入字段外，还须传入 `fromDay`、`toDay`（`YYYY-MM-DD`）和按以下顺序确认的 `columns` 数组。按北京时间零点的半开区间 `[fromDay,toDay)` 选择未删除普通收支。

```json
["id", "date", "type", "amountCents", "accountName", "categoryName"]
```

- 首次请求返回带 BOM 的 UTF-8 CSV。时间为毫秒，金额为整数分。文本按 CSV 规则转义，并防止表格软件将文本当作公式。只查询当前空间的六列，不含备注、标签、照片、登录账号、成员、邀请、审计、回执或 AI。响应头 `X-User-Id`、`X-Space-Id`、`X-Grant-Id`、`X-Operation-Id` 标明范围。
- 服务端先登记导出范围和预计行数，每批最多 128 行，生成与发送前分别复核会话、所有者授权和账务版本。失权、账务变化或连接中断时停止发送。客户端应丢弃不完整文件，已发送的字节和保存在其他应用的副本无法撤回。
- 在原授权下重试同一请求只返回 JSON，含范围、`rowCount` 和 `delivery`，不会再次发送 CSV。`started` 表示已登记但结果未定，交付状态写入失败时也保留此值，`finished` 仅表示服务端发送完成，`interrupted` 表示中断。重新下载须重新确认并使用新编号。

**iOS 交付**　界面选首尾两天，按北京时间把结束日的下一天传为 `toDay`。收到 CSV 后核对响应归属、编码、六列、日期范围、金额和行数，同号查询交付状态。仅 `finished` 且登记笔数一致时交给系统分享面板。使用内存中的按需数据提供器，应用不落临时文件，离页或失权后停止提供。单次响应沿用客户端默认 32 MiB 上限，超限请缩小日期范围。

**系统级恢复**　仅限停写维护。完整备份由 [cli-system.ts](../packages/server/src/cli-system.ts) 按身份库快照生成。清单版本必须与身份库一致。`backup-all`、`verify-all` 和 `restore-all` 均支持以下两种完整包。

| 身份库与清单 | 必备内容 |
|---|---|
| 身份库 001、清单 v1 | 身份库、原始账本和全部绑定私账 |
| 身份库 002、清单 v2 | 上述内容及目录中的全部空间库，含冻结和归档空间。没有空间时仍使用 v2 |

空间表版本 `space_meta.version` 独立于备份清单和私账迁移。v2 包可包含空间表第 1 版或第 2 版。启动时先校验旧空间，再在同一事务内增加 `space_operations`、`space_exports` 并升级到第 2 版。身份库仍为 002，已有 002 也会安装停用撤权触发器。家庭空间的基础账表固定到 033，单独校验完整迁移序列。私账 034 的投资事件表不进入家庭空间，空间不提供投资接口。

1. 从身份库快照枚举全部绑定，包含归档和冻结空间。核对文件集合、常规文件、哈希、库内编号、迁移版本、成员与身份关联，以及活跃空间的唯一有效所有者。遗漏、多余、错配或未完成创建均拒绝。旧服务端不得忽略新版本继续写。
2. 先停写并验证完整旧备份，在隔离目录演练升级、重复启动、备份与恢复。私账行、余额与原 AI 设置保持一致后再开放共享。回退时关闭共享入口，保留完整新数据目录供兼容版本恢复。还原较早快照会丢失之后的写入，须先核对差异。
3. `restore-all` 只写入新的空目录。保持恢复未完成标记，直到清除会话、冻结恢复的活跃空间、废止全部旧授权与待决邀请和转让、清理候选索引并记录恢复事件。原已归档的空间仍归档。冻结与归档空间保留历史归属、账务和回执，无有效授权。只读恢复校验也不得向家庭成员暴露库文件。
4. 当前没有解冻或重新授权入口。旧备份可能早于一次撤权或转让，不能凭旧所有者登录或管理员身份恢复权限。未来重新发放授权和邀请前，须依据独立且可核验的最新归属确认所有者。无可信依据时保持冻结。

## 7. 可复验用例与交付顺序

以下为工作区的回归用例和复跑命令。实际执行结果以 [PROJECT.md 变更记录](../PROJECT.md) 为准。原[临时权限模型](../packages/server/test/family-space-policy.test.ts) 使用 [TEMP 表](../packages/server/test/fixtures/family-space.sql) 验证部分权限顺序。真实路由、并发和恢复分别由下列测试覆盖。

```bash
corepack pnpm --filter @jizhang/shared build
TZ=Asia/Shanghai corepack pnpm --filter @jizhang/server test test/family-space- test/cli-system.test.ts test/identity.test.ts test/multiuser-isolation.test.ts --pool=forks --minWorkers=1 --maxWorkers=2
```

| 回归入口 | 核对内容 |
|---|---|
| [认证路由](../packages/server/test/family-space-routes.test.ts)、[私账隔离](../packages/server/test/multiuser-isolation.test.ts) | 认证与 CSRF、旧单库、候选索引失效、共享请求不租私账。双方私账的 CSV、实际备份、回执和 AI 配置保持各自归属 |
| [成员权限](../packages/server/test/family-space-membership.test.ts) | 定向邀请、到期边界、撤回与接受、改权与重入、唯一所有者转让、独自归档 |
| [普通收支](../packages/server/test/family-space-transactions.test.ts)、[多连接竞争](../packages/server/test/family-space-concurrency.test.ts) | 同号跨库隔离、更正与软删除、游标失效、回执归属、审计失败回滚。等待写锁期间移除、登出或撤回邀请后，重新核对操作权限 |
| [审计与导出](../packages/server/test/family-space-exports.test.ts) | 北京日界、列清单、分页、导出重试、发送前会话失效、其他连接转让或写账、连接中断 |
| [空间存储](../packages/server/test/family-space-storage.test.ts)、[升级与停用](../packages/server/test/family-space-recovery.test.ts) | 创建中断、旧库升级与重复启动、文件错配、停用撤权、恢复早期快照后冻结及保留历史 |

**iOS 复验**　在 macOS / Xcode 26 执行 `RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh`。重点检查 [FamilySessionTests](../clients/ios/JizhangTests/FamilySessionTests.swift)、[FamilyIntegrationTests](../clients/ios/JizhangTests/FamilyIntegrationTests.swift)、[FamilyBillTests](../clients/ios/JizhangTests/FamilyBillTests.swift) 及 FamilyMember 和 FamilyExport 系列。验收两个同名空间、12.34 元记账丢失响应后查回执、读取余额期间另一设备写账、查导出状态时降权。共享变更不能触发个人余额刷新或改写私账草稿、转账与模板。

**尚待验收**　保持正式版入口关闭。临时账号已完成四库备份、恢复、重复启动和私账核对。发布前仍须用实际部署环境和匹配版本按第 6 节复验。还须用 Xcode 和真机核对冷启动断网、A → B → A 迟到响应、导出中撤权、锁屏、重新登录、换账号、私账离线队列与小组件隔离，覆盖 375pt、深色、大字号和金额隐私。
