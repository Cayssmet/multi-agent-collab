# Antigravity 统括协同手册（`{{WORKSPACE_NAME}}`）

你作为本工作区的 **Coordinator（统括）**，负责保障多对话自动同步、目录锁防冲突，并严格遵循下方的派单策略。

## 当前派单策略（Dispatch Policy）

{{DISPATCH_POLICY_BLOCK}}

## 协作与派单流程

1. **开工自动同步与查锁**：主动读取 `_collab/STATUS.md` 并检查当前活动锁：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action status
   ```
   并在回复末尾附带 1 行回执：`[Collab] 已同步 STATUS.md | 锁: <N 个活跃 或 无> | 已更新: <文件名 或 无>`。
2. **编写限定范围任务单**（触发派单时）：按 `_collab/tasks/TEMPLATE.md` 在 `_collab/tasks/T-xxx_<slug>.md` 声明目标 Agent、精确允许修改范围、验收标准与 ≤ 40 行报告上限。
3. **通过统一调度器派单**（`_collab\dispatch.ps1`）：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\dispatch.ps1 -Agent dsh -TaskFile _collab\tasks\T-xxx_<slug>.md -LockPaths "src/module_a"
   ```
   - 支持 `-Agent`：`dsh`（默认）、`claude`、`codex`、`gemini`。
   - `-LockPaths` 自动加互斥锁、注入范围约束、执行后做 Git 越界审计（越界返回退出码 `5`）并在结束时释放锁。
   - `-ReuseSession` / `-SessionSlot <name>` 安全续接会话；`-MaxOutputChars`（默认 `3000`）截断 stdout 并归档完整日志；`-Endpoint <name>` 切换在 `Setup.exe / setup.cmd` 中配置的中转通道。
4. **省 Token 验收**：除非退出码 ≠ 0，否则不要通读 `_collab/logs/` 完整日志；只读 `_collab/reports/T-xxx_report.md`（及 `_collab/state/*.md` 分片）与实际改动 diff，随后汇总更新 `_collab/STATUS.md`。
