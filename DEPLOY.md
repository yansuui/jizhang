# Jizhang 个人记账软件 · 部署与恢复

Jizhang 是自托管的个人记账软件，当前由 iOS 客户端连接 Fastify API。服务端使用 SQLite，支持邀请码注册；身份保存在 `auth.db`，每个账号使用独立账本和 AI 配置。完整数据结构与维护边界见 [账号与恢复](./docs/MULTIUSER.md)。

本文描述当前仓库的部署流程，不代表已在某台服务器执行。实际发布记录见 [PROJECT.md](./PROJECT.md)。`deploy/` 中 2026 年 10 月的固定主机切换、单库备份和清理记录保留为历史资料，使用前需按当前多账号结构复核。

## 1. 组件与配置

```text
iPhone → HTTPS 反向代理 → 127.0.0.1:8081 → Fastify API → /data
                                               └→ 可选私有抠图服务
```

API 镜像不包含 Web 页面，根路径、旧登录页和静态页面返回 JSON 404。API 只发布宿主机回环端口，不接管现有代理的 80/443。默认 Compose 只启动记账服务，抠图按需启用。

| 配置 | 用途 |
|---|---|
| 根目录 `.env` | Docker Compose 读取并注入容器，按 `.env.example` 配置 |
| `packages/server/.env` | 本地开发与 CLI 使用，生产容器不会自动读取该文件 |
| `DATA_DIR` | 数据目录，容器内默认为 `/data` |
| `JIZHANG_USERNAME` | 初始管理员名称或离线重置密码的目标账号 |
| `JIZHANG_PASSWORD_HASH` | 启动配置校验项，不会创建登录账号；登录密码由 CLI 设置 |
| `JIZHANG_AI_ENCRYPTION_KEY` | 可选 AI 密钥加密配置，64 位十六进制；升级必须保留原值 |
| `TZ` | Compose 固定 `Asia/Shanghai`，用于收支日历与预算日期 |
| `JIZHANG_IMAGE` | 待部署的明确镜像标签，现有部署应保留上一版本 |

数据库、照片、会话和备份需要受保护的持久存储。照片以 SQLite BLOB 保存；AI 加密密钥在环境配置中，必须与数据分别妥善保管。

## 2. 全新实例

以下命令用于没有旧账本的新实例，在仓库根目录执行。需要 Docker、Compose 2.24+，以及与目标主机架构匹配的构建环境。

```bash
cp .env.example .env
# 编辑 .env，设置账号、镜像标签及所需的可选配置。
docker compose config --quiet
docker compose build jizhang

# 在交互式终端创建初始账号，此时服务尚未启动。
docker compose run --rm jizhang node packages/server/dist/cli.js set-password
docker compose up -d --force-recreate jizhang
curl -fsS http://localhost:8081/api/v1/health
```

首次设置与之后离线改密都要求所有服务和维护写入者停止。现有账本升级不需要重新初始化密码。其他用户由管理员生成邀请码后自行注册，不继承管理员的账本或 AI 配置。

## 3. 构建与传送镜像

可以在目标主机构建，也可在资源充足且架构匹配的机器构建后传送镜像。以下标签为示例，发布时替换为可追溯的版本：

```bash
JIZHANG_IMAGE=jizhang:api-release docker compose build jizhang
docker save -o jizhang-api-release.tar jizhang:api-release
# 将镜像文件传送至目标服务器，再在服务器执行：
docker load -i jizhang-api-release.tar
```

只传源码时，可生成不含真实环境、数据库、备份和本机依赖的包：

```bash
python deploy/create-source-bundle.py --output artifacts/jizhang-api-source.tar.gz
python deploy/create-source-bundle.py --verify artifacts/jizhang-api-source.tar.gz
```

需要附带抠图源码时加 `--include-cutout`。同时传送生成的摘要文件，在新目录校验和解压；不要覆盖生产 `.env`、原 Compose 文件或数据目录。源码包不等于预构建镜像，也不包含 iOS 安装包。

## 4. 保留数据升级现有实例

**投资收益（私账迁移 034）**　先停写并验证完整备份，再升级服务端和 iOS。已有私账首次打开时新增空的 `investment_events` 表，不回填手动本金或历史收支。家庭空间基础账表保留 033。完整恢复包保留个人投资记录和操作回执，普通收支与转账 CSV 不含投资事件。升级后核对账户现金、持仓估值和净资产历史。旧客户端看不到持仓及缺价说明，新客户端连旧服务端时提示升级。旧服务端会漏算现金变动和持仓，已有投资事件时不可直接降级。回退前停写，保留整套新数据，使用匹配的旧镜像和升级前完整备份在隔离目录恢复，逐笔核对备份后的变更。

**分期付款（迁移 033）**　先制作并验证完整备份，再升级服务端和 iOS。旧账本从空分期表开始，不回填历史消费。已有的消费、转账及费用仍是普通账目，CSV 不包含分期安排和转账关联。旧客户端看不到分期表，新客户端遇到旧服务端会提示升级。旧服务端会提前把全部分期本金算入账单，且缺少关联操作保护。存在分期记录后不可直接降级继续记账。需要回退时先停写，核对升级后新增的数据，再用匹配版本和完整备份隔离验证恢复。

**借入借出（迁移 032）**　升级前先制作并验证完整备份。先更新服务端，再更新 iOS。旧客户端仍可读取账户合计，但看不到借款明细，新客户端连接旧服务端会提示升级。旧服务端不计算本金和应收应付。写入借款后请勿直接换回旧镜像继续记账。如需回退，停止写入、另存最新完整数据，使用兼容的服务端或恢复升级前备份并逐笔核对之后的新增记录。恢复旧备份不会保留备份之后的写入。

先确认正在使用的容器、镜像、Compose 目录和数据挂载，保留原配置与镜像。以下以容器名 `jizhang` 为例，只检查必要字段，避免输出完整环境：

```bash
docker ps
docker inspect --format '{{json .Mounts}}' jizhang
docker inspect --format '{{json .Config.Labels}}' jizhang
docker inspect --format '{{.Image}}' jizhang
```

以实际检查结果为准，保留账号、认证配置、会话有效期、AI 加密密钥、数据权限及原反向代理。先按下一节完成完整备份和隔离恢复验证，再更换镜像。

对于已存在的命名卷，在 `.env` 设置精确的 `JIZHANG_DATA_VOLUME`，每次 Compose 操作都加 `docker-compose.migration.yml`：

```bash
docker compose -f docker-compose.yml -f docker-compose.migration.yml config --quiet
docker compose -f docker-compose.yml -f docker-compose.migration.yml up -d --no-build --force-recreate jizhang
docker compose -f docker-compose.yml -f docker-compose.migration.yml ps
curl -fsS http://localhost:8081/api/v1/health
```

如果原来是 bind mount，用 `docker-compose.bind.yml` **替代** migration 配置，并将 `JIZHANG_DATA_BIND` 设为检查过的绝对目录。该配置拒绝创建不存在的目录。运行用户为 UID/GID 1000，保留原有正确权限。

生产实例若还有 `runtime.override.yml`、`image.override.yml` 或固定项目名，所有维护命令继续按原顺序带齐。不要仅运行默认 Compose 而意外接到新空卷。数据库迁移按各账本打开时的版本执行；迁移与新增客户端应按 [PROJECT.md](./PROJECT.md) 标注的顺序发布，通常先升级服务端。

## 5. 完整备份、验证与恢复

应用内 `/backups` 只生成当前账号的个人账本快照，不包含身份库。旧的单用户 `backup` / `restore` 命令会拒绝多账号部署，不能作为当前服务的完整备份流程。

在维护窗口停止所有共享存储的服务与写入者，使用与生产一致的配置执行以下命令。示例用默认 Compose，现有部署须带齐上一节的配置：

```bash
docker compose stop jizhang
docker compose run --rm jizhang node packages/server/dist/cli.js backup-all /data/system-backups
# 使用上一步实际输出的完整恢复包目录。
docker compose run --rm jizhang node packages/server/dist/cli.js verify-all /data/system-backups/<bundle>
docker compose up -d jizhang
```

首次启动新版服务或运行新版 `set-password` 前，先用原版本停写、制作并验证完整备份。身份库会从 001 升至 002，个人账本最新迁移为 034。旧服务端会拒绝新版身份库。需要回退时保留完整新目录，使用升级前的匹配镜像和备份在独立目录恢复，并核对备份后新增的数据。

`backup-all` 为身份库和所有绑定账本创建包含 WAL 已提交内容的一致性快照，记录 SHA-256 清单。身份库 001 对应 v1 清单，002 对应 v2 清单，均支持校验和恢复。v2 必须包含所有共享空间，含冻结与归档库。`verify-all` 核对文件集合、摘要、完整性、表、迁移、外键、空间身份和成员归属。创建中断应先用匹配版本完成启动恢复。发现缺库或错配时保留现场，禁止补建空库或手改迁移记录。完整恢复包不会自动清理。另行复制到受保护的异地位置，并保留匹配的加密密钥与部署配置。

升级到家庭共享 API 版本前先停写并保留完整备份。首次启动会核对并升级第 1 版空间表，追加成员操作记录和导出状态表，身份库仍为 002，家庭空间基础账表仍为 033，个人账本按需升至 034。升级后旧服务端不能打开第 2 版空间。回退前须停写并核对新增数据，保留完整目录。已升级的空间请使用兼容版本恢复。只有多账号模式注册 `/api/v1/spaces`，即使客户端入口关闭，升级后认证接口也可用。

恢复使用匹配版本的 CLI，在受保护的维护环境中指向完整包和一个新的空目录：

```bash
node packages/server/dist/cli.js restore-all /protected/bundle /protected/recovered-data
```

恢复前须提供与部署匹配的运行环境和依赖；在容器内执行时，将上述目录映射到可读写的维护路径。恢复不会直接替换正在使用的目录。完成后再将服务数据挂载切换到恢复目录，保留原目录用于核对。恢复会使旧会话失效，需要重新登录。恢复的活跃共享空间全部冻结，已归档空间仍归档。旧授权、待决邀请和转让均失效，保留账务、回执和审计。当前没有解冻入口。只有依据独立的最新归属证明核对后才能重新授权，不能直接沿用备份中的所有者。

在隔离环境验证多个账号的登录、个人收支、余额、物品照片和 AI 配置，确认账号没有串账，再切换正式服务。恢复中断的目录会留下 `.jizhang-restore-in-progress` 并被拒绝启动，应换新空目录重试。存储锁 `.jizhang-storage.lock` 也不能在仍有写入者时删除。

## 6. HTTPS 与现有反向代理

根据实际拓扑选择 [宿主机代理示例](./deploy/Caddyfile.host.example) 或 [容器代理示例](./deploy/Caddyfile.container.example)，只修改本服务站点，保留其他域名和证书存储。

- **Caddy 为宿主机服务或使用 host 网络**：上游为 `127.0.0.1:8081`，无需 `docker-compose.caddy.yml`。
- **Caddy 使用 bridge 网络**：按实际共享网络配置 `JIZHANG_CADDY_NETWORK` 并加 `docker-compose.caddy.yml`，上游为 `jizhang-api:8081`；容器自己的回环地址不是 API。

确认真实配置挂载后，在已有 Caddy 容器内验证和重载。以下配置路径为占位值，执行前替换：

```bash
docker exec caddy caddy validate --config /actual/inspected/path/Caddyfile --adapter caddyfile
docker exec caddy caddy reload --config /actual/inspected/path/Caddyfile --adapter caddyfile
```

DNS 与证书使用自己的实际域名。代理转发完整 API 路径，移除旧 Web 页面的 SPA 回退；在私有上游场景保留 `TRUST_PROXY=true`，不向公网开放 8081。

## 7. 可选个人物品抠图

普通物品和照片操作不依赖抠图。在资源足够的主机上，配置 `JIZHANG_ITEM_CUTOUT_SERVICE_URL=http://jizhang-cutout:8090` 和测试过的 worker 镜像，再按原部署配置启用 profile：

```bash
docker compose --profile cutout build jizhang-cutout
docker compose --profile cutout up -d --no-build jizhang jizhang-cutout
```

worker 仅连接内部网络，不发布端口；Compose 限制为 2 CPU、3 GiB 内存及 512 MiB 临时文件系统。不适合直接加到 1 GiB 主机。模型、数据生命周期和验证要求见 [抠图说明](./packages/cutout/README.md)。

## 8. 验收与回退

从源码目录运行只读 API 检查，分别检查本机与自己的真实 HTTPS 地址：

```bash
node packages/server/scripts/check-api-only.mjs http://localhost:8081
# 第二次将参数替换为自己的 HTTPS 服务地址。
```

iPhone 验收包括登录与会话恢复、个人收入记录、日常收支记录、账户余额、退款与转账、预算、导入导出、照片及所用的 AI 功能。新离线记账还需验证重启、重连、回执丢失和切换账号；仅健康检查通过不能替代这些操作。

回退前停止所有写入者，先保留新增记录的完整备份。更换旧镜像不会撤销数据库迁移，必须确认旧版本兼容当前结构；已存在多个账号时，单用户镜像不能直接读取新数据树。需要数据回退时，使用验证过的完整恢复包和独立目录，并核对备份后的新增记录。

保留上一镜像、配置、完整备份和恢复演练结果直到验收结束。不要使用 `docker compose down -v`、卷清理或猜测的数据目录处理升级。历史固定主机记录见 [生产维护记录](./deploy/API-PRODUCTION-README.md)，其中旧脚本的适用范围不替代本文。
