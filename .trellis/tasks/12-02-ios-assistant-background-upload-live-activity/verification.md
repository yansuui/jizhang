# iOS 后台图片上传与 Live Activity 交付验证

## 交付源

- 仓库：`https://github.com/yansuui/jizhang`
- 分支：`main`
- 提交：`6a7333243f95b8191e4882c228e8ea18d9f5381b`
- 变更重点：模拟器不再把不可观测的落盘保护属性当作失败；生产代码仍使用 `completeUntilFirstUserAuthentication` 与原子写入选项，真机目标继续检查 `.protectionKey`。

## Windows / 生成与静态检查

- `python clients/ios/scripts/generate_project.py`：通过；生成器报告 79 个 application、7 个 shared、5 个 widget、24 个 test Swift 文件。
- 生成后的 `Jizhang.xcodeproj/project.pbxproj` 无漂移。
- `python ./.trellis/scripts/task.py validate 12-02-ios-assistant-background-upload-live-activity`：通过。
- `git diff --check`：通过。
- Windows 无 Xcode；未声称本机运行 XCTest 或 device build。

## GitHub macOS 证据

- Workflow：[iOS build and IPA #47](https://github.com/yansuui/jizhang/actions/runs/46848899929)
- Run ID：`46848899929`；Xcode：16.4 (16F6)；macOS runner：`macos-15-intel`。
- Simulator XCTest：**297 tests, 0 failures**；日志同时报告 `** TEST SUCCEEDED **`。
- Release device build：`** BUILD SUCCEEDED **`；脚本检查 app 与嵌入 `JizhangWidgets.appex` 的 arm64 架构，并完成 unsigned IPA 打包。
- 诊断日志已下载到本地 `clients/ios/build/downloads/46848899929-diagnostics/`。

## IPA 产物与独立核验

- 本地文件：`clients/ios/build/downloads/46848899929/Jizhang-unsigned.ipa`
- 状态：`READY_FOR_LOCAL_INSTALL`（unsigned；尚未在实体 iPhone 上签名/安装）。
- `download-ipa.ps1` 验证 CI checksum 与 workflow `headSha`：通过。
- 本地 SHA-256：`3b9f1db7fe53d07b7f3f0704cf7756ffc75b819a7161ad572f58e06b51ed19c0`。
- `verify_ipa.py`：通过 ZIP 结构与主 bundle 检查；明确不等价于签名、安装或运行时证明。
- IPA 内容核对：主 bundle `com.yansuu1.jizhang.ios`，iPhoneOS，版本 `0.1.0` / build `47`；嵌入扩展 `com.yansuu1.jizhang.ios.widgets`，extension point `com.apple.widgetkit-extension`，package type `XPC!`，版本/build 与主 app 一致；app 与 widget 二进制均存在；`NSSupportsLiveActivities=true`。
- `build-metadata.json` 的 commit 与 run head SHA 一致，minimum OS 为 iOS 17.0，签名字段为 unsigned、需本地 Sideloadly 签名。

## 未覆盖的实体设备边界

以下项目未在本次 Windows/GitHub 环境直接验证，不能宣称已完成：

- Sideloadly 签名、Apple ID/Developer Mode、实体 iPhone 安装与启动。
- 锁屏退后台、系统终止进程后的后台 URLSession 恢复、网络/服务器识别耗时和真实进度回调。
- 用户从多任务界面强制退出后的取消行为（系统边界，不承诺继续上传）。
- Live Activity 权限关闭/用户手动关闭、Always-On/节能状态下的显示，以及支持 Dynamic Island 的硬件外观。
- 免费 Apple ID 签名是否授予 App Group / Live Activity 相关能力。
- 真实服务端图片识别链路；本次 XCTest 使用 URLProtocol 注入验证客户端契约，不证明后台守护进程调度或重定向行为。

实现仍遵循任务中的平台例外：后台 URLSession 会自动跟随重定向，最终 origin/path/MIME/size 与 TLS challenge 检查是防御层，不是后台发送前阻止重定向传输的保证；现有上传 endpoint / reverse proxy 必须直接返回，服务端未改动。
