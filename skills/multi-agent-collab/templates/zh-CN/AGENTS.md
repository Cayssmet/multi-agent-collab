# Multi-Agent & Multi-Session 协作协议（`{{WORKSPACE_NAME}}`）

本工作区启用了**多对话自动同步防冲突**与**可选多 Agent 协作**（支持 Antigravity、DeepSeek Harness / DSH、Claude Code、Codex CLI、Cursor、Gemini CLI）。

## 共享协作目录（`_collab/`）

| 路径 | 职责 |
| :--- | :--- |
| `_collab/STATUS.md` | 全局当前状态板（≤ 150 行）。修改文件前自动读取，不盲目并发覆盖。 |
| `_collab/REGISTRY.json` | 活跃会话与互斥目录锁租约表（防止多对话同时改同一目录）。 |
| `_collab/state/<session>.md` | 单会话状态分片（多对话并发时写自己的分片，不直接抢写 `STATUS.md`）。 |
| `_collab/HANDOFF_LOG.md` | 追加式交接日志（仅末尾追加）。 |
| `_collab/tasks/T-xxx.md` | 派发给下级执行器的限定范围任务单。 |
| `_collab/reports/T-xxx_report.md` | 执行器产出的精简回报（≤ 40 行）。 |

## 强制规范（每个新对话自动生效，无需用户提醒）

1. **开工自动同步**：修改代码前主动读取 `_collab/STATUS.md` 并检查 `_collab/REGISTRY.json`，严禁修改其他活跃会话已锁定的路径。
2. **强制 1 行同步回执**：凡本轮读取或更新了 `_collab/` 文件，必须在回复末尾附带一行极简回执，让用户一眼确认同步状态：
   `[Collab] 已同步 STATUS.md | 锁: <N 个活跃 或 无> | 已更新: <文件名 或 无>`
3. **禁止并发覆盖 `STATUS.md`**：多对话并发或下级执行时，只写 `_collab/state/<session>.md` 与 `_collab/reports/T-xxx_report.md`，由统括会话（或单会话）统一合并进 `_collab/STATUS.md`。
4. **完工必留痕**：完成修改后，更新 `_collab/state/<session>.md`（或 `_collab/STATUS.md`），在 `_collab/HANDOFF_LOG.md` 末尾追加一行记录，并释放目录锁。
5. **严守范围边界**：执行 `_collab/tasks/T-xxx.md` 时，只允许修改声明的 `允许修改范围`，执行报告控制在 40 行以内。
6. **严禁密钥泄露与根目录杂物**：绝不向 `_collab/` 或代码库写入 API Key/Token/密码；临时脚本放入 `_collab/tmp/`。

## 派单策略（Dispatch Policy）

{{DISPATCH_POLICY_BLOCK}}
