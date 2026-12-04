# 协同交接日志（Append-Only）

> 每次完成任务后在文件末尾追加一条精简记录，不要改写历史记录。

---

### [{{DATE}}] [Bootstrap] 初始化双 Agent 协同骨架 (`{{WORKSPACE_NAME}}`)
- **任务单**：初始化
- **改动文件**：
  - `AGENTS.md`（双方共享协作协议）
  - `_collab/STATUS.md`、`_collab/HANDOFF_LOG.md`
  - `_collab/tasks/TEMPLATE.md`、`_collab/tasks/T-000_context_export.md`
  - `_collab/reports/README.md`
- **下一步**：若在 DSH 桌面端已有本项目的历史上下文，可先执行 `_collab/tasks/T-000_context_export.md` 将现状沉淀至 `_collab/STATUS.md`；否则直接由 Antigravity 派发 `T-000` 或 `T-001`。
