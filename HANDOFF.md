# 1. 当前总目标与验收标准

完成含小组件换号与刷新修复的 iOS 构建、签名和真机验收。第 99 版是修复前基线。新版需通过完整工作流与两份 IPA 核验，再在授权设备上确认安装、登录、小组件和 PLAN.md 的 A3、A4。保留已部署后端。

# 2. 已完成改动清单

- 2027-01-01 工作区续修。`clients/ios/Jizhang/Core/LedgerWidgetSync.swift` 的 `refresh` 在访问共享文件前检查客户端会话与取消状态，每次网络读取后核对会话、刷新顺序及本机账本版本。`clients/ios/JizhangTests/LedgerWidgetTests.swift` 新增 4 项回归，`PLAN.md` 和 `PROJECT.md` 已更新。未推送或打包。保留工作区已有的本机签名检查脚本、说明和 A3、A4 服务端回归。
- 2027-01-01 12:00:33 UTC，后端 `e8cfec3eb63399fd948c41acff8a64db35aef172` 已部署，镜像 `jizhang:api-e8cfec3-20270101-9fb0a08d`。状态和摘要见 `artifacts/release-20270101/deployment-result.json`、`deployment-result.md`。本轮没有执行任何生产操作。
- `ef36ca169a9649f2eb2d92982bff3977f00d6714` 已推送到 main，含 `clients/ios/JizhangTests/ScreenPreviewTests.swift` 的四个截图用例修复和生产发布记录。相对第 95 版无产品代码变化。已通过 #97 复验这四个截图用例，无需重新提交。
- 用户已将 `8a73333324fe974588faf34ef2ec64e365615539` 随 `b920315b68772de1ddb92766c8878e30b24534e8` 推送到 main。两个提交之间 iOS 及其工作流不变。`8a73333` 仅包含 `clients/ios/JizhangTests/AssistantDailyReviewNavigationTests.swift`、下列两个 IPA 脚本及 `PROJECT.md` 第 1、4、5、6 节的相关段落。没有产品代码、后端或工作流改动。导航测试 `testReminderOpensItsResultFromAPushedChatAndRepeatTapDoesNotInferAgain` 的 `waitForChat` 要求每次点击后新增对应读取且连续两次主窗口转场空闲，保留各 10 秒时限及 A → B → A、创建次数、推理次数、请求编号和账本版本断言。超时打印模拟读取和窗口状态，停止后续点击。
- `clients/ios/scripts/verify_ipa.py`、`clients/ios/scripts/test_verify_ipa.py` 支持直接校验 ZIP（必传 GitHub 工件的 `--archive-sha256`）或已独立核对来源的解压目录。使用 GitHub 完整提交号、运行 ID 和构建号。见 `PROJECT.md` 第 4 节。
- `artifacts/release-20270101/` 中的 `final-delivery.json`、`ios-followup-run.json`、`ios-run97-result.json`、`RELEASE.md` 已记入终态。该目录不提交。第 95 版工件保留在 `clients/ios/build/downloads/53134678604/`，包括 `Jizhang-unsigned.ipa`、`widgets/Jizhang-widgets.ipa` 与清单。

# 3. 已运行验证与真实结果

- 本次在 Linux 复核 #99 原 ZIP 摘要和已解压目录，两份 IPA 均通过。4 项新增测试在 #99 同步代码上均失败，涉及旧客户端误清新快照、部分读取后 401、同步中记账及两次刷新重叠。修复后 Swift 6.2.3 提取运行 23 项非界面 XCTest 通过，加上 1 项临时双账本汇总回放，优化编译下连续 25 轮通过。251 份 Swift 默认与 DEBUG 解析、重建工程比对、34 项 Python 脚本测试和 5 项色板检查均通过。隔离副本 shared、server 构建及 PROJECT.md 第 5.5 节 UTC 回归 8 个文件 140 项通过。未执行新版 Xcode 工作流、签名或真机操作。
- [#99](https://github.com/yansuui/jizhang/actions/runs/53147245768) 在 `b920315b68772de1ddb92766c8878e30b24534e8` 完成手动全量运行。Xcode 26.6，iPhone Air 模拟器，851 项全部通过。复盘提醒导航用时 6.649 秒通过，仍有两条单帧多次更新导航警告。借款、分期、月报、存钱截图通过。59 项测试导出的 159 张截图与清单一致，含启动图 160 个 PNG 完整性通过。Release 主程序与小组件构建成功。两份 ZIP 与 GitHub 摘要一致，两份 IPA 的元数据及内容核验通过，小组件版主程序与扩展的 App Group 声明匹配。见 `artifacts/release-20270101/ios-run99-result.json` 和 `clients/ios/build/downloads/53147245768/`。

- [#98](https://github.com/yansuui/jizhang/actions/runs/53145753922)（`b920315`）推送构建通过。已按 GitHub 核对 IPA 和诊断工件的摘要，Release App 和 Widget 构建成功。两份 IPA 校验通过，小组件版双端 App Group 声明符合预期。文件在 `clients/ios/build/downloads/53145753922/`，详见 `artifacts/release-20270101/ios-run98-result.json`。未运行 XCTest 或模拟器截图，仍需本机签名。

- [#97](https://github.com/yansuui/jizhang/actions/runs/53136494501) 已结束，`run_tests=true`，诊断包 SHA-256 与 GitHub 公开工件摘要一致。日志为 `Executed 851 tests, with 1 failure (0 unexpected)`。#94 失败的借款、分期、月报、存钱截图测试全部通过。唯一失败为 `AssistantDailyReviewNavigationTests.swift:183`，`Asynchronous wait failed: Exceeded timeout of 10 seconds, with unfulfilled expectations: "New review replaced the pushed chat".`，退出码 65，未上传 IPA。#94 该导航用例曾通过，两次都有单帧多次更新导航的警告，不能仅凭警告判断根因。
- Linux 从提交对应的树隔离导出 iOS 工程，Swift 6.2 按 Swift 5 模式在默认和 DEBUG 两种条件下解析 251 个文件，重复生成 Xcode 工程无差异，5 份 plist、权限和隐私文件可解析。用 swiftc 提取并运行 9 项导航逻辑 XCTest 和 3 项模拟控制器与测试网络检查，全部通过。未执行 UIKit 或 SwiftUI 原生集成测试。
- `python3 -m unittest discover -s clients/ios/scripts -p 'test_*.py'` 19 项和 `python3 clients/ios/scripts/verify_palette.py` 5 项通过。第 95 次运行仅打包，未执行 XCTest。重新核对 GitHub 工件摘要，ZIP 与解压目录 5 个文件逐一相同，两种输入均通过检查。CLI 指定错误提交、运行号、构建号或摘要时均退出 1 且不输出包摘要。普通版 SHA-256 为 `cc932efbb55ff9cccf799436f4e9a5ba48137d50f74558f33598fc3aaa99cf49`，小组件版为 `d84b1174499c6ac452bf85054758f36bd0d10e7ea749fe4fc90df5036c37b31e`，均需本机签名。
- Linux 隔离副本按锁文件安装依赖，两包构建通过。UTC 下按 PROJECT 第 5.5 节复跑 7 个重点文件 125 项通过。北京时间全量 shared 565 项、server 2,071 项通过。首轮副本漏复制 `docs/migrations/022-template-to-tag.sql`，补齐原文件后该组 10 项和全量均通过。
- 前次后端部署已核对完整停写备份、旧版与新版校验及隔离恢复、健康检查与公网 API。身份库 002，两个账号的私账版本 [21, 34]，保留按需升级。生产无家庭空间。未验证真实家庭空间、真机、真实 AI 或抠图。

# 4. 未完成事项与下一步第一条指令

1. 在含修复的源码上用 macOS / Xcode 26 执行 `RUN_TESTS=1 bash clients/ios/scripts/ci-build.sh`，或在获准推送后核对新提交的完整 iOS 工作流。先查 `LedgerWidgetTests` 新增 4 项，再按 PROJECT.md 第 4 节使用新提交、运行 ID、构建号和工件摘要复核两份 IPA。无需重跑 #99。
2. 用本机签名工具与授权设备检查安装、启动、登录和通知 A → B → A，另核对小组件版主程序与扩展描述文件授权同一 App Group、金额刷新和换号清理。当前 Linux 容器无 Xcode、签名及真机验收条件。不要索取或展示密钥、证书或用户登录信息。
3. 继续 PLAN.md A3 和 A4，按独立测试账本记录设备、系统版本、离线重放、余额、隔离与其他可见功能的实测结论。已通过的模拟器检查不能代替真机验收。

# 5. 关键约束与已排雷结论

- 不再部署、不重复迁移、不触碰生产数据、密钥、原卷或回退备份。升级后的原卷不能直接换旧镜像回退。金额整数分、毫秒时间戳、北京时间、服务端派生余额、私账隔离、AI 确认和家庭正式入口关闭保持不变。
- 用户的 `b920315` 已包含计划、项目状态、交接、隔离测试和分页基准等改动。工作区仍有大量行尾差异，先用 `git diff --ignore-cr-at-eol --stat` 辨别。不要覆盖、回退或一并提交。不要提交 HANDOFF.md、配置、日志和下载工件。
- GitHub 公开工件经 nightly.link 获取，先核对 GitHub 官方运行页给出的压缩包 SHA-256 后再读取。诊断工件保留 5 天，IPA 工件保留 14 天。工作区保留第 95、98、99 版，均未包含本次小组件修复。
