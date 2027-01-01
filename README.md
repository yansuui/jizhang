# Jizhang · 个人记账软件

Jizhang 是一款自托管的**个人记账软件**，用于记录个人收入与日常开销、核对账户余额、安排预算和储蓄。通过 iPhone 上的 SwiftUI 客户端连接自己的账本服务；服务支持邀请码注册，每个账号拥有独立账本、照片、AI 对话和 AI 配置。

当前维护 **iOS 17+ 客户端、WidgetKit 桌面小组件和 Fastify API 服务**。服务端使用 SQLite，仅提供 API。Web、Android 和鸿蒙客户端已退役并从仓库移除。

## 文档入口

| 文档 | 内容 |
|---|---|
| [使用说明](./USAGE.md) | 日常收支记录、个人收入记录、退款、转账、预算和数据备份 |
| [项目现状](./PROJECT.md) | 当前架构、功能边界、计算规则、待验收项和变更记录 |
| [开发计划](./PLAN.md) | 下一版的交付条件、日常记账改进、查账性能与后续扩展 |
| [iOS 客户端](./clients/ios/README.md) | 原生功能、构建、IPA 下载、安装与小组件签名 |
| [部署说明](./DEPLOY.md) | 新建服务、保留数据升级、完整备份恢复和回退 |
| [账号与恢复](./docs/MULTIUSER.md) | 邀请注册、账号隔离、密码维护与多账本恢复 |

## 主要功能

- **日常收支记录**：速记键盘与卡片表单、[常用模板](./USAGE.md#常用模板)、分类与标签、搜索和日期筛选、关联退款、账户间转账、回收站，以及合并查看不同来源的记录。
- **个人收入记录**：区分工资收入、其他收入与退款；支持收入按比例分配和历史误记更正，同一笔收入只计一次。
- **账户与余额**：创建、编辑、排序、停用账户，设置默认支付账户、图标与颜色，核对实际余额并保留可撤销的差额记录。
- **[分期付款](./USAGE.md#分期付款)**　将已记的信用卡消费分期出账，查看每期本金、预计费用和待还金额。用已有还款转账核对，支持提前结清和退货。
- **[投资收益](./USAGE.md#投资收益)**　用人民币记录买卖、交易费、现金分红与手动报价，核对持仓成本、收益和净资产。[查看交互示例](./docs/ui-preview/investments.html)。
- **[借入借出](./USAGE.md#借入借出)**　查看待收、待还本金和到期日，记录部分归还、实际利息与结清。本金往来不计入日常收支。
- **[信用卡账单](./USAGE.md#信用卡账单与还款)**　按卡设置账单日、还款日和账户页提醒，查看已出账、未出账、已还与待还。还款走转账，退款按实际收款账户抵扣。
- **预算与计划**：自然月总预算和分类限额、四用途资金、[存钱目标与进度提醒](./USAGE.md#存钱目标)、周期账单规则与逐笔确认、[固定支出与订阅](./USAGE.md#固定支出与订阅)。
- **[消费异常提醒](./USAGE.md#消费异常提醒)**　从计划页核对大额支出、疑似重复、分类突增和预算风险。可调整阈值、忽略单条或关闭提醒，原账单与余额保持不变。
- **[本月预算建议](./USAGE.md#本月预算建议)**　从月度预算核对历史支出、固定开销与存钱目标，可请 AI 从已有方案中推荐。确认保存仅更新当月预算总额。
- **[消费健康度](./USAGE.md#消费健康度)**　按月查看结余率、预算使用率和负债变化。可回到收支记录、月报与净资产历史核对，默认关闭。
- **[消费习惯分析](./USAGE.md#消费习惯分析)**　从收支统计按分类、频次和时段对照两期支出，可逐笔核对。仅在确认后将分组汇总交给 AI 选读。
- **统计与回顾**：分类、流向、收支日历、[月度收支报告](./USAGE.md#月度收支报告)与可选 AI 选读、[年度收支报告](./USAGE.md#年度收支报告)、净消费与收入构成、按现有账目回溯的净资产趋势。
- **离线记账**　联网获取选项后，可新增普通收支和转账，也可[离线修改最近查看的普通账单](./USAGE.md#离线修改普通账单)。仅同步已确认的操作，遇到版本冲突会保留修改供核对。
- **导入与备份**：账单及转账 CSV、微信和支付宝文件审核导入、多图本地 Vision OCR 识账、个人账本快照及部署者使用的完整恢复包。
- **可选 AI 助手**：对话查询、图片识账、旧账整理建议与每日复盘；所有记账修改均先预览、后确认。服务商密钥在服务端加密保存。
- **个人物品与外观**　[物品折旧与持有成本](./USAGE.md#物品折旧与持有成本)支持关联购入支出、退款核对、维修费和售出回收。支持物品照片、贴纸陈列柜、可选私有抠图服务、六套主题、深浅色、金额隐私和桌面小组件。

上述为当前仓库实现范围。投资收益、本月预算建议、消费健康度、月度收支报告、物品折旧与持有成本、消费习惯分析、消费异常提醒、年度收支报告、固定支出与订阅、存钱目标、分期付款、借入借出、信用卡账单、离线记账、预算、净资产趋势等近期改动仍有 Xcode 或真机验收项；已实现、已验证与已部署的状态分别记录在 [PROJECT.md](./PROJECT.md)，不能仅凭功能清单推断安装版本已包含这些改动。

金额全程以整数分保存，时间戳使用毫秒。余额、收支合计和分配结果由服务端计算，日历以 `Asia/Shanghai` 为准。转账不计入收入或支出；退款按到账期计入收入，保留原始支出金额。工资是个人收入的一种来源，相关接口命名沿用现有实现。

## 仓库结构

| 路径 | 职责 |
|---|---|
| `clients/ios/` | SwiftUI iPhone 应用、WidgetKit 扩展、XCTest 和 IPA 构建脚本 |
| `packages/server/` | Fastify API、SQLite、认证和维护 CLI |
| `packages/shared/` | 收支、日期、余额及账单解析的共享规则 |
| `packages/cutout/` | 可选的个人物品照片抠图服务 |
| `docs/ui-preview/` | 界面示意图和交互原型，使用示例数据 |
| `deploy/` | Caddy 示例、部署与历史维护工具 |
| `Dockerfile`、`docker-compose*.yml` | API 镜像、新建部署及现有卷或目录的升级配置 |

## 本地开发

需要 Node.js **22.12+** 和 pnpm **10.12.2**。在仓库根目录安装依赖，并为开发配置独立的数据目录：

```bash
pnpm install --frozen-lockfile
cp .env.example packages/server/.env
# 编辑 packages/server/.env，确认 DATA_DIR 指向独立的开发数据目录。
pnpm build
# 在交互式终端初始化账号；执行时不要启动服务或其他写入进程。
pnpm --filter @jizhang/server cli set-password
pnpm dev
```

`pnpm dev` 会先构建 shared，再同时监听 shared 和 server。健康检查为 `http://localhost:8081/api/v1/health`。复制 `.env` 不会创建可登录账号；后续离线改密也必须使用与服务相同的环境和数据目录。

常用验证命令：

```bash
pnpm --filter @jizhang/shared build
pnpm --filter @jizhang/shared test
pnpm --filter @jizhang/server lint
pnpm --filter @jizhang/server typecheck
pnpm --filter @jizhang/server test
pnpm --filter @jizhang/server build
python clients/ios/scripts/verify_palette.py
```

iOS 原生构建需要 Mac 和 Xcode 26，也可使用 GitHub Actions 的 `macos-26` 工作流。默认只构建和打包；手动运行时勾选「运行测试和模拟器截图」才会运行 XCTest。完整命令与安装步骤见 [iOS 说明](./clients/ios/README.md)。

## 自托管部署

仅对**全新实例**，在根目录准备 `.env` 后执行：

```bash
cp .env.example .env
# 编辑 .env，设置账号及所需的可选配置。
docker compose config --quiet
docker compose build jizhang
docker compose run --rm jizhang node packages/server/dist/cli.js set-password
docker compose up -d --force-recreate jizhang
curl -fsS http://localhost:8081/api/v1/health
```

现有实例升级请按 [DEPLOY.md](./DEPLOY.md) 保留原数据挂载、配置与 AI 加密密钥，并验证完整备份。API 只发布 `127.0.0.1:8081`，由已有反向代理提供 HTTPS。

物品抠图按需启用；未配置时仍可管理物品和照片。个人账本快照不包含账号身份库，完整恢复需要包含 `auth.db`、所有账号私账和全部已登记空间的恢复包，具体流程见 [账号与恢复](./docs/MULTIUSER.md)。

服务端已实现[家庭共享账本 API](./docs/family-ledger.md)。加入家庭需要单独接受邀请，每个共享账本从空账开始，个人收支、照片和 AI 配置保持独立。iOS 已接入在线切换，当前仅在 Debug 构建提供[验收入口](./USAGE.md#家庭共享账本)，正式版入口仍关闭。可查看[交互预览](./docs/ui-preview/family-ledger.html)。
