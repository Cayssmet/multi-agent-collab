# 任务单：T-XXX <简短标题>

- **派发方**：Antigravity (Coordinator)
- **执行 Agent**：`dsh`（可选：`dsh` / `claude` / `codex` / `gemini`）
- **权限模式**：`workspace-write`（或 `read-only`）
- **锁定路径**：`<path1>`（写入 `_collab/REGISTRY.json`，防多对话并发冲突）
- **回执路径**：`_collab/reports/T-XXX_report.md`

## 1. 任务目标
（明确要解决的问题或交付物）

## 2. 允许修改范围（严格遵守）
- 允许修改：
  - `<path1>`
  - `_collab/reports/T-XXX_report.md`
  - `_collab/state/<session>.md`（多对话并行时写入分片状态，不直接覆盖 `STATUS.md`）
  - `_collab/HANDOFF_LOG.md`（仅末尾追加）
- 禁止修改：
  - 除上述列表外的任何业务源码、配置文件与根目录文件

## 3. 具体步骤与要求
1. 先阅读 `_collab/STATUS.md` 并确认 `_collab/REGISTRY.json` 无路径冲突。
2. ...

## 4. 验收标准
- [ ] 命令/测试 `<cmd>` 通过
- [ ] 回执已写入 `_collab/reports/T-XXX_report.md`（≤ 40 行，含：执行结论、改动文件清单、验证命令与关键输出摘要、遗留风险/阻塞）
- [ ] 已在 `_collab/HANDOFF_LOG.md` 末尾追加一条精简交接记录
