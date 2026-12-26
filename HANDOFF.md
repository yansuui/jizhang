# 1. 当前总目标与验收标准

完成 iOS 桌面小组件共享权限修复与 B 版个人页、首页头像四栏导航，在下一次原生构建和签名真机上复核，并向用户说明当前统计功能、口径和可用范围。用户本轮只要求查看统计，尚未要求修改统计功能。

# 2. 已完成改动清单

- 本会话以仓库 main 的 0cd3764（第 64 次构建）为基线。工作区尚未提交。原有多处 CRLF 差异和用户原有 PROJECT.md 内容须保留，核对用 git diff --ignore-cr-at-eol。项目说明与变更记录已同步到 PROJECT.md，安装和导航说明已同步到 clients/ios/README.md。
- 小组件。clients/ios/Shared/LedgerWidgetSnapshot.swift 的 LedgerWidgetSnapshotStore.resolveGroup、sharedGroup 优先获取原组，兼容主包名与组名同步追加 10 位团队标识。clients/ios/Shared/AppTheme.swift 的 defaultSharedDefaults 与快照共用容器标识。clients/ios/Shared/LedgerWidgetViews.swift 与 clients/ios/Jizhang/Features/My/LedgerWidgetStatusView.swift 区分容器无权限与未同步，显示主 App 实际可访问的组或默认组、指明设置路径。clients/ios/scripts/ci-build.sh 保留原未签名包，新增 widgets/Jizhang-widgets.ipa，在打包时用临时签名携带并读回两端 App Group 声明。clients/ios/scripts/download-ipa.ps1 新增 -Widgets 及对应校验。clients/ios/JizhangTests/LedgerWidgetTests.swift 增加目录识别、读写、越界组拒绝及链接测试。
- 用户选定 B 版「我的」并采用 C 版的首页左上角头像入口。clients/ios/Jizhang/App/JizhangApp.swift 的 JizhangApp、MainTabView 管理 homePath、登录前暂存链接及切换账号清空，两个系统版本均为首页、账单、计划、AI 助手四栏。clients/ios/Jizhang/Core/JizhangDeepLink.swift 保留 jizhang://my 映射到 home + [.profile]。clients/ios/Jizhang/Features/Home/HomeView.swift 把识图移到右上角与记一笔并排。clients/ios/Jizhang/Features/My/MyView.swift 引入 ProfileAvatar、ProfileSettingsView、ProfileSecurityView、ProfileImportReminders 等，保留账户、转账、分类、标签和导入、导出与备份、回收站，管理员邀请权限和退出确认不变。clients/ios/Jizhang/Features/My/NativeDataModels.swift 的 ProfileImport.pending 只展示当前 API 会话内独立平台导入和 CSV 的未完成批次或预览。clients/ios/Jizhang/Features/Bills/BillsView.swift 的更多菜单承接周期及待确认账单。clients/ios/Jizhang/Features/Plan/PlanView.swift 的工资入口承接工资记录。
- clients/ios/JizhangTests/AppAuditRegressionTests.swift 改为遍历实际标签。clients/ios/JizhangTests/NativeWorkspaceTests.swift 增加未完成、结果未明、完成后的卡片状态断言。clients/ios/JizhangTests/ScreenPreviewTests.swift 增加个人页、深色大字、设置截图用例。交互示意稿在 clients/ios/build/preview/profile-navigation.html 与同名 PNG、/mnt/data/profile-navigation.html 与同名 PNG，旧三版对比仍保留在 my-navigation.html、my-options.png。原型均为示意数据，未进入正式 App。
- 统计只读核查，没有改动统计代码。clients/ios/Jizhang/Features/Home/HomeView.swift 的本月收支卡片「统计」和快捷格「收支统计」通向 clients/ios/Jizhang/Features/My/LedgerStatisticsView.swift。上半部切换本月和近 30 天，显示原始支出、支出笔数、退款收入、分类金额与占比，点击分类打开相同区间的该类支出账单。下半部独立请求近 6 个月，点柱图或月份行选中并显示收支，按月可看工资和退款。选中历史月不会刷新上方分类，区间筛选也不改变六个月趋势。没有收入分类排行、按账户筛选、自定义区间、结余或环比展示。首页隐藏余额开关未延伸至统计页。
- packages/server/src/routes/stats.ts、packages/server/src/services/stats-service.ts、packages/shared/src/stats-window.ts 提供服务端权威汇总。月收入含普通收入、工资和退款，退款计入收入且原支出保持毛额，转账不计，软删排除。近 30 天为滚动 720 小时。categoryShare 支持任意合法起止毫秒、精确账户和分类，monthlyTrendSeries 可锚定历史月份并给出 1 至 36 个月，空月补零。availableRange 仅计算未删除普通交易的日期界限，不覆盖仅有工资的月份。poolTrend 是旧预算结转池，不等于四用途资金；packages/server/src/services/assistant-business-tools.ts 的 stats.query 也可调用上述部分统计。

# 3. 已运行验证与真实结果

- 旧的第 64 次构建 51892071045、0cd3764 在 Xcode 26.6 通过 518 项 XCTest。该记录早于本会话所有改动，不能作为当前版本的原生验收。第 64 版 IPA 主 App 和 Widget 都没有 LC_CODE_SIGNATURE 或 embedded.mobileprovision。
- Linux 上用 /tmp/jizhang-batch-swift/usr/bin/swiftc -frontend -parse -swift-version 5 验证 149 份 Swift 文件，普通与 -D DEBUG 两种编译条件均通过。python3 clients/ios/scripts/verify_palette.py 的 5 项全部通过。修改文件的 git diff --check 通过。bash -n clients/ios/scripts/ci-build.sh 通过。
- bash /tmp/jizhang-widgets.xmH81Xni/swift-test.sh 的 8 项 Linux 临时适配 XCTest 通过。PowerShell /tmp/jizhang-widgets.xmH81Xni/test-download.ps1 使用模拟 gh 的 5 种下载场景通过。用 Linux rcodesign 和临时适配的打包命令对旧第 64 版二进制读回两端声明，错误组名按预期报 JizhangWidgets.appex has unexpected App Groups: ['group.invalid']。尚未执行 Apple codesign 原生打包。
- /tmp/jizhang-profile-check.xFmUCzMJ/test 的 2 项 Linux 测试通过，链接解析使用真实代码，导入状态测试使用简化容器。node /tmp/jizhang-my.MQPFnZyo/check-profile.js 在其所在目录执行，1200、375、320 三种宽度的交互原型导航通过。尚未执行新的原生截图用例。
- 统计测试使用 /tmp/ledger-stats-H3HPlA 隔离副本，复制仓库 packages/server 和 shared 源码与测试，复用 /tmp/jizhang-batch-server.dn7MYZ 已安装的 Linux 依赖。首次遇到 runtime: failed to create new OS thread (have 5 already; errno=11) 与 Error: The service was stopped。分别在两个包中使用 GOMAXPROCS=2 TZ=Asia/Shanghai ./node_modules/.bin/vitest run --maxWorkers=1 --minWorkers=1 --no-file-parallelism test/*stats* 后，服务端 test/stats.test.ts 的 52 项、共享 test/stats-window.test.ts 的 24 项全部通过。没有检查用户真实账单，未运行新的 iOS 构建。

# 4. 未完成事项与下一步第一条指令

1. 新会话先读 PROJECT.md、HANDOFF.md 以及上文列明的相关文件，联系用户最近的统计需求。现状核查已完成。未得到进一步的统计改造需求前保持只读。可优先讨论选中月份联动分类、账户筛选和历史区间。
2. 用户已说小组件放到下次运行时一起看。下次具备 macOS 或用户安排新 CI 构建时，跑 bash clients/ios/scripts/ci-build.sh，验证四栏、首页头像、导航返回、设置、导入提醒与各入口，核对两个 IPA 及 widgets 子目录校验文件和两端声明。未经要求不要自动推送代码。
3. 签名真机能用时，检查主 App 和扩展最终签名及各自描述文件的 App Group 是否一致，登录后在首页左上角头像 → 设置 → 桌面小组件执行同步并查看桌面。签名方式和设备状态目前未由用户确认。

# 5. 关键约束与已排雷结论

- 账务金额使用整数分，日期为毫秒，服务端按 Asia/Shanghai 口径。不在客户端累加分页账单替代权威总额。退款计入收入，不抵减支出。AI 和导入确认流程不得自动写账。所有状态按 APIClient.identity 隔离。
- 无共享容器不得读出或伪造金额。Widget 不联网、不持有会话。临时签名只能提供权限声明，最终是否获授权由重签与设备决定。原始第 64 版二进制不含本会话的新 Swift 代码。
- Linux 无 Xcode、SwiftUI、iOS SDK。浏览器原型、语法检查与适配测试无法替代原生编译和签名真机验证。工作区存在历史 CRLF 差异，不要批量格式化、回滚或覆盖其他改动。本次仅覆盖本交接文件。
