# Jizhang 个人记账软件 · 原生客户端

本目录维护 Jizhang 个人记账软件的 iPhone 客户端，用于个人收入记录、日常收支记录、账户核对和生活预算。完整功能状态见 [PROJECT.md](../PROJECT.md)，日常操作见 [USAGE.md](../USAGE.md)。本目录与 `packages/` 平级，不是 pnpm workspace 成员（根 `pnpm-workspace.yaml` 只含 `packages/*`），`pnpm -r` 不会扫描这里。

```
clients/
└─ ios/   # SwiftUI / iOS 17+ 原生应用（iOS 26 液态玻璃 + WidgetKit 桌面小组件）
```

iPhone 客户端的完整说明、契约与构建安装步骤见 [clients/ios/README.md](./ios/README.md)。历史 Android 与鸿蒙工程已于 2026-12-24 从仓库移除。
