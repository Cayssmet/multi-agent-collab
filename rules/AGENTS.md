---
trigger: always_on
---
# Multi-Agent Collab Auto-Sync Rule (Global Always-On)

**Activation gate**: Apply this rule **only** when the active workspace root contains `_collab/STATUS.md` or `_collab/REGISTRY.json`. If neither file exists, ignore this rule completely.

## Mandatory Auto-Awareness & Visibility (Zero Manual Reminders)

1. **Auto-sync before acting**: On your first substantive turn in a `_collab/` workspace (before editing files or planning changes), silently read `_collab/STATUS.md` and inspect `_collab/REGISTRY.json` (or run `lock_manager.ps1 -Action status`). Do **not** wait for the user to remind you.
2. **Never edit locked paths**: If another active session holds a lock on a path you need to modify, stop and report the conflict instead of overwriting their work.
3. **Mandatory 1-line sync receipt**: Whenever you read or update `_collab/` files during a turn, include a single compact status line at the end of your reply so the user can verify synchronization at a glance:
   - Format: `[Collab] Synced STATUS.md | Locks: <N active or none> | Updated: <STATUS.md / state/<id>.md / HANDOFF_LOG.md / none>`
4. **Keep `_collab/` fresh when finishing work**: After completing code or doc changes, update `_collab/state/<session>.md` (when concurrent) or `_collab/STATUS.md` (when solo/consolidating), append one brief line to `_collab/HANDOFF_LOG.md`, and release any lock you claimed.
5. **Follow workspace Dispatch Policy**: Check the workspace's `AGENTS.md` / `GEMINI.md` for its active Dispatch Policy:
   - **Balanced (Sync-First, default)**: Multi-session sync & locking is primary. Dispatch to DSH/external executors only when the user explicitly requests it (e.g., `@dsh`, `派给DSH`, `dispatch`) or for heavy tasks (>5 files batch refactor, massive log/codebase sweeps, long iterative build/test loops).
   - **Quota-Saver (Aggressive Offload)**: Proactively dispatch multi-file coding (≥3 files), boilerplate generation, log analysis, and iterative compile/debug loops to DSH/relay endpoints via `dispatch.ps1`, reserving the Coordinator for planning, review, and final verification.
