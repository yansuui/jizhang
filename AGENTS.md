# Project Instructions

## Project Status Document

Read `PROJECT.md` at the repository root before starting work to understand the current architecture, implemented features, accounting invariants, and build/test commands.

When completing a feature, API change, or significant fix, update `PROJECT.md` (the relevant feature/constraint section and the change log) in the same change so future sessions stay accurate.

## Pirten 会话自动交接规则（Codex CLI）

本站单会话上限为 100 次调用或 250K 输入 tokens，不启用上下文压缩。长任务中持续记录当前会话累计助手/工具轮次并估算输入上下文用量。正常阶段继续开发、验证与排查，无需提前打断任务。

### 触发条件

满足以下任一条件时，立即开始交接。

- 当前会话累计助手/工具轮次达到 **78～80 轮**。
- 估算输入上下文已接近 **180K～200K tokens**。遇到大量长日志或大文件时提前触发。

### 写入交接文件后停下

仅收尾当前最小改动，使其可编译或能明确定位问题，不再开始新的大规模重构。在仓库根目录创建或覆盖 `HANDOFF.md`，按顺序写齐以下五节。

1. **当前总目标与验收标准** — 用一句话说明最终目标和通过条件。
2. **已完成改动清单** — 精确列出修改过的文件路径、关键函数或符号及改动要点。
3. **已运行验证与真实结果** — 记录实际运行的命令、通过项、仍存在的失败点及原样报错摘要。
4. **未完成事项与下一步第一条指令** — 按顺序写明新会话接手后立刻要做的 1～3 步。
5. **关键约束与已排雷结论** — 明确不能触碰的边界及已尝试但行不通的方案。

写完文件后停止工作，在回复中原样提醒用户。

> 当前会话已接近 80 轮安全交接点，我已把完整进度、文件清单与下一步指令写入 `HANDOFF.md`。请新开一个会话，首句直接发送：`阅读 HANDOFF.md 继续执行`，即可无缝续接。

### 新会话接手

当用户要求「阅读 HANDOFF.md 继续执行」时，先完整阅读 `HANDOFF.md` 及其中提到的关键文件，再从「下一步第一条指令」继续推进，避免重复已完成的改动。全部任务验收完成后，可按需更新或清理 `HANDOFF.md`。
