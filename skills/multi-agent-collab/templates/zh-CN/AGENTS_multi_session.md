# 同工作区多对话协同协议（`{{WORKSPACE_NAME}}`）

本工作区支持**多个对话 / 多个 Agent 会话并发协作**（如在 DSH 桌面端同时开多个对话分别负责不同模块）。所有对话必须遵守以下防冲突协议。

## 共享目录（`_collab/`）

| 路径 | 职责 |
| :--- | :--- |
| `_collab/STATUS.md` | 全局当前状态板（建议 ≤ 150 行）。开工必读；并发时不要多人直接覆盖。 |
| `_collab/REGISTRY.json` | 活跃对话注册与目录锁租约表（由 `_collab/lock_manager.ps1` 维护）。 |
| `_collab/state/<session-id>.md` | 每个对话专属的状态分片（防并发覆盖 `STATUS.md`）。 |
| `_collab/HANDOFF_LOG.md` | 追加式交接日志（只允许末尾追加，不改历史）。 |
| `_collab/lock_manager.ps1` | 目录锁管理工具（支持 `status` / `claim` / `check` / `release`）。 |

## 每次对话的 4 步标准动作

1. **开工先读状态与锁表**：先读 `_collab/STATUS.md` 并检查当前锁定目录：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action status
   ```
2. **改文件前先占锁（冲突即停）**：为本对话起一个简短会话名（如 `dsh-flight`、`dsh-ui`），认领自己要改的目录，并记下输出的 `OWNER_TOKEN`：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action claim -SessionId "<你的会话名>" -Agent dsh -Paths "<目录1>","<目录2>" -Task "<任务简述>"
   ```
   - 返回退出码 `3`（`[LOCK CONFLICT]`）：另一活跃对话正锁定重叠目录，**严禁强行修改**；
   - 返回退出码 `4`（`[LOCK ERROR]`）：`REGISTRY.json` 损坏（fail-closed 保护），请先人工检查修复；
   - 长任务需要续租时运行：`_collab\lock_manager.ps1 -Action renew -SessionId "<你的会话名>" -OwnerToken "<token>"`。
3. **完工写分片状态 + 追加日志 + 输出 1 行同步回执**：
   - 将本轮进展、改动文件、验证结果与未决事项写入 `_collab/state/<你的会话名>.md`（≤ 40 行）；
   - 在 `_collab/HANDOFF_LOG.md` 末尾追加一条精简交接记录；
   - 若当前没有其他活跃对话冲突（或用户明确要求汇总），再将各 `_collab/state/*.md` 合并整理进 `_collab/STATUS.md`；
   - 在回复末尾附带 1 行同步回执：`[Collab] 已同步 STATUS.md | 锁: <N 个活跃 或 无> | 已更新: <文件名 或 无>`。
4. **完工凭 Token 释放目录锁**：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action release -SessionId "<你的会话名>" -OwnerToken "<token>"
   ```

## 硬约束
- 绝不向 `_collab/` 或源码中写入 API Key、Token 或密码。
- 严禁修改已被其他活跃会话锁定的目录或文件。
- 临时诊断脚本请放入对应模块或 `_collab/tmp/`，勿散落在工作区根目录。
