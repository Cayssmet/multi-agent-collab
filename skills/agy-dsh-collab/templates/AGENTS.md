# Multi-Agent Collaboration Protocol (`{{WORKSPACE_NAME}}`)

This workspace is collaboratively maintained by two agents:
- **Antigravity (Coordinator / 统括)**: Architecture decisions, task decomposition, code review, final verification, and updating `_collab/STATUS.md`.
- **DeepSeek Harness / DSH (Executor / 下级执行)**: Heavy exploration, log analysis, script writing, iterative compilation/debugging, and executing scoped task orders in `_collab/tasks/`.

## Shared Source of Truth (`_collab/`)

| Path | Role |
| :--- | :--- |
| `_collab/STATUS.md` | Compact current project state (keep under ~150 lines). Read before starting work. |
| `_collab/HANDOFF_LOG.md` | Append-only chronological handoff log. |
| `_collab/tasks/T-xxx.md` | Scoped task orders issued by Coordinator. |
| `_collab/reports/T-xxx_report.md` | Concise execution reports written by Executor. |

## Mandatory Rules (Both Agents)

1. **Read before acting**: Always read `_collab/STATUS.md` (and the assigned task file if executing a task) before modifying files.
2. **Respect scope boundaries**: When executing a task order (`_collab/tasks/T-xxx.md`), ONLY modify files within its declared `允许修改范围`. Do not touch locked or unrelated directories.
3. **Write concise reports**: After finishing a task, write `_collab/reports/T-xxx_report.md` (keep under ~40 lines: summary, exact modified files, verification command & result, open risks/blockers) and append one brief entry to `_collab/HANDOFF_LOG.md`.
4. **No secret leakage**: Never write API keys, tokens, or passwords into `_collab/` files or tracked source files.
5. **Avoid workspace clutter**: Place new temporary/diagnostic scripts inside the relevant module or `_collab/tmp/` rather than adding root-level scratch files.
