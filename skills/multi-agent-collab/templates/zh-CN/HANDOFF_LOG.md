# 协同交接日志（Append-Only）

> 每次完成任务后在文件末尾追加一条精简记录，不要改写历史记录。

---

### [{{DATE}}] [Bootstrap] 初始化多 Agent 协同骨架 (`{{WORKSPACE_NAME}}`)
- **任务单**：初始化
- **改动文件**：
  - `AGENTS.md`（多 Agent / 多对话共享协作协议）
  - `_collab/STATUS.md`、`_collab/REGISTRY.json`、`_collab/HANDOFF_LOG.md`
  - `_collab/state/`（多对话分片状态目录）
  - `_collab/tasks/TEMPLATE.md`、`_collab/tasks/T-000_context_export.md`
  - `_collab/reports/README.md`
- **下一步**：若在其他 Agent 桌面端已有本项目的历史上下文，可先执行 `_collab/tasks/T-000_context_export.md` 导出记忆；否则直接由统括方派发 `T-000` 或 `T-001`。
