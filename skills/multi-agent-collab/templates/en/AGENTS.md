# Multi-Agent & Multi-Session Collaboration Protocol (`{{WORKSPACE_NAME}}`)

This workspace supports concurrent collaboration across **multiple sessions** and **multiple AI coding agents** (e.g., Antigravity, DeepSeek Harness / DSH, Claude Code, Codex, Gemini CLI):
- **Coordinator**: Architecture decisions, directory lock coordination, task decomposition, code review, and consolidating `_collab/STATUS.md`.
- **Executor**: Heavy codebase sweeps, log analysis, multi-file implementation, iterative build/test loops, and executing scoped task orders in `_collab/tasks/`.

## Shared Source of Truth (`_collab/`)

| Path | Role |
| :--- | :--- |
| `_collab/STATUS.md` | Compact global project state (≤ 150 lines). Consolidated by Coordinator; read before starting work. |
| `_collab/REGISTRY.json` | Active session registry & mutex-backed directory lock leases (prevents concurrent write collisions). |
| `_collab/state/<session>.md` | Per-session status shard (use when multiple sessions work in parallel instead of overwriting `STATUS.md`). |
| `_collab/HANDOFF_LOG.md` | Append-only chronological handoff log. |
| `_collab/tasks/T-xxx.md` | Scoped task orders issued by Coordinator. |
| `_collab/reports/T-xxx_report.md` | Concise execution reports (≤ 40 lines) written by Executor. |

## Mandatory Rules (All Agents & Sessions)

1. **Read & check locks first**: Always read `_collab/STATUS.md` and check `_collab/REGISTRY.json` before modifying files. Never touch paths locked by another active session.
2. **No concurrent `STATUS.md` clobbering**: Parallel sub-sessions and executors must write their own `_collab/state/<session>.md` shard and `_collab/reports/T-xxx_report.md`, leaving global `_collab/STATUS.md` consolidation to the Coordinator (unless explicitly authorized in `Allowed Paths`).
3. **Respect scope boundaries**: When executing `_collab/tasks/T-xxx.md`, ONLY modify files within its declared `Allowed Paths`.
4. **Write concise reports**: Keep `_collab/reports/T-xxx_report.md` under ~40 lines (summary, exact modified files, verification command & result, open risks/blockers) and append one brief entry to `_collab/HANDOFF_LOG.md`.
5. **No secret leakage**: Never write API keys, tokens, or passwords into `_collab/` or tracked source files.
6. **Avoid workspace clutter**: Place temporary scripts inside `_collab/tmp/` rather than workspace root.
