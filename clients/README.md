# clients/ — 原生客户端工程（与 `packages/` 平级）

本目录不是 pnpm workspace 成员（根 `pnpm-workspace.yaml` 只含 `packages/*`），`pnpm -r` 不会扫描这里。

```
clients/
└─ ios/   # SwiftUI / iOS 17+ 原生应用（iOS 26 液态玻璃 + WidgetKit 桌面小组件）
```

iPhone 客户端的完整说明、契约与构建安装步骤见 [clients/ios/README.md](./ios/README.md)。历史 Android 与鸿蒙工程已于 2026-12-24 从仓库移除。
