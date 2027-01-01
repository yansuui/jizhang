# 1. 当前总目标与验收标准

完成本次 iOS 交付。保留已部署后端，修复第 97 次原生测试中唯一失败的每日复盘提醒导航用例。验收需要在同一候选提交上启用测试运行 iOS 工作流，确认 XCTest 和模拟器截图通过、Release App 和 Widget 构建成功、两份 IPA 及元数据校验通过。重签、真机安装和登录单独记录。

# 2. 已完成改动清单

- 2027-01-01 12:00:33 UTC，后端 `e8cfec3eb63399fd948c41acff8a64db35aef172` 已部署，镜像 `jizhang:api-e8cfec3-20270101-9fb0a08d`。状态和摘要见 `artifacts/release-20270101/deployment-result.json`、`deployment-result.md`。本轮没有执行任何生产操作。
- `ef36ca169a9649f2eb2d92982bff3977f00d6714` 已推送到 main，含 `clients/ios/JizhangTests/ScreenPreviewTests.swift` 的四个截图用例修复和生产发布记录。相对第 95 版无产品代码变化。已通过 #97 复验这四个截图用例，无需重新提交。
- 本地 main 已提交 `8a73333324fe974588faf34ef2ec64e365615539`（父提交 `ef36ca1`），未推送。仅包含 `clients/ios/JizhangTests/AssistantDailyReviewNavigationTests.swift`、下列两个 IPA 脚本及 `PROJECT.md` 第 1、4、5、6 节的相关段落。没有产品代码、后端或工作流改动。导航测试 `testReminderOpensItsResultFromAPushedChatAndRepeatTapDoesNotInferAgain` 的 `waitForChat` 要求每次点击后新增对应读取且连续两次主窗口转场空闲，保留各 10 秒时限及 A → B → A、创建次数、推理次数、请求编号和账本版本断言。超时打印模拟读取和窗口状态，停止后续点击。
- `clients/ios/scripts/verify_ipa.py`、`clients/ios/scripts/test_verify_ipa.py` 支持直接校验 ZIP（必传 GitHub 工件的 `--archive-sha256`）或已独立核对来源的解压目录。使用 GitHub 完整提交号、运行 ID 和构建号。见 `PROJECT.md` 第 4 节。
- `artifacts/release-20270101/` 中的 `final-delivery.json`、`ios-followup-run.json`、`ios-run97-result.json`、`RELEASE.md` 已记入终态。该目录不提交。第 95 版工件保留在 `clients/ios/build/downloads/53134678604/`，包括 `Jizhang-unsigned.ipa`、`widgets/Jizhang-widgets.ipa` 与清单。

# 3. 已运行验证与真实结果

- [#97](https://github.com/yansuui/jizhang/actions/runs/53136494501) 已结束，`run_tests=true`，诊断包 SHA-256 与 GitHub 公开工件摘要一致。日志为 `Executed 851 tests, with 1 failure (0 unexpected)`。#94 失败的借款、分期、月报、存钱截图测试全部通过。唯一失败为 `AssistantDailyReviewNavigationTests.swift:183`，`Asynchronous wait failed: Exceeded timeout of 10 seconds, with unfulfilled expectations: "New review replaced the pushed chat".`，退出码 65，未上传 IPA。#94 该导航用例曾通过，两次都有单帧多次更新导航的警告，不能仅凭警告判断根因。
- Linux 从提交对应的树隔离导出 iOS 工程，Swift 6.2 按 Swift 5 模式在默认和 DEBUG 两种条件下解析 251 个文件，重复生成 Xcode 工程无差异，5 份 plist、权限和隐私文件可解析。用 swiftc 提取并运行 9 项导航逻辑 XCTest 和 3 项模拟控制器与测试网络检查，全部通过。未执行 UIKit 或 SwiftUI 原生集成测试。
- `python3 -m unittest discover -s clients/ios/scripts -p 'test_*.py'` 19 项和 `python3 clients/ios/scripts/verify_palette.py` 5 项通过。第 95 次运行仅打包，未执行 XCTest。重新核对 GitHub 工件摘要，ZIP 与解压目录 5 个文件逐一相同，两种输入均通过检查。CLI 指定错误提交、运行号、构建号或摘要时均退出 1 且不输出包摘要。普通版 SHA-256 为 `cc932efbb55ff9cccf799436f4e9a5ba48137d50f74558f33598fc3aaa99cf49`，小组件版为 `d84b1174499c6ac452bf85054758f36bd0d10e7ea749fe4fc90df5036c37b31e`，均需本机签名。
- Linux 隔离副本按锁文件安装依赖，两包构建通过。UTC 下按 PROJECT 第 5.5 节复跑 7 个重点文件 125 项通过。北京时间全量 shared 565 项、server 2,071 项通过。首轮副本漏复制 `docs/migrations/022-template-to-tag.sql`，补齐原文件后该组 10 项和全量均通过。
- 前次后端部署已核对完整停写备份、旧版与新版校验及隔离恢复、健康检查与公网 API。身份库 002，两个账号的私账版本 [21, 34]，保留按需升级。生产无家庭空间。未验证真实家庭空间、真机、真实 AI 或抠图。

# 4. 未完成事项与下一步第一条指令

1. 在有 GitHub 写权限的环境执行 `git status --short`、`git log -3 --oneline`、`git ls-remote origin refs/heads/main`。上次远端 `ef36ca1`，最新完整运行 #97，候选 `8a73333` 在本地 main，已核对暂存内容并提交，无需重提。当前容器无 Xcode，实际推送返回 128，`could not read Username`。不要在聊天中发送凭据。
2. 如在另一个已有父提交的仓库，先核对 `artifacts/release-20270101/ios-8a73333.bundle` 的 SHA-256 为 `12dc67a18b2f6dcd5018c21028b1bab062f3ecc2d18f25966bf19a4abc262704`。已在独立仓库用 `git bundle verify` 和 `git fetch` 验证可取回同一提交。本工作区已有提交，无需导入。确认远端仍为其父提交后运行 `git push origin 8a73333324fe974588faf34ef2ec64e365615539:refs/heads/main`。若远端已更新，先核查差异，禁止强推。检查同一提交是否已有完整运行。若没有，手动运行 iOS 工作流并开启“运行测试和模拟器截图”。自动推送默认只打包。
3. 复核 #97 失败用例及四个截图用例，失败时从新工件的 `logs/tests.log` 取首条实际错误。通过后下载对应 `Jizhang-ios-<构建号>` 工件，核对外层摘要，使用 `verify_ipa.py` 检查两份 IPA。更新交付记录并继续 PLAN.md 的真机验收。

# 5. 关键约束与已排雷结论

- 不再部署、不重复迁移、不触碰生产数据、密钥、原卷或回退备份。升级后的原卷不能直接换旧镜像回退。金额整数分、毫秒时间戳、北京时间、服务端派生余额、私账隔离、AI 确认和家庭正式入口关闭保持不变。
- 仓库已有大量行尾差异及其他工作区未提交的 PLAN.md、README.md、PROJECT.md、packages/server/test/multiuser-isolation.test.ts 和分页基准等。用 `git diff --ignore-cr-at-eol --stat` 辅助辨别，禁止覆盖、回退或一起提交。不要提交 HANDOFF.md、配置、日志和下载工件。
- GitHub 公开工件此次经 nightly.link 获取，先核对官方 API 给出的压缩包 SHA-256 后再读取。诊断工件保留 5 天，IPA 工件保留 14 天。工作区已保留第 95 版。本地提交的测试尚未经过 Xcode 验证，不能宣称 #97 全绿或提供 #97 安装包。
