# Antigravity Coordinator Playbook (`{{WORKSPACE_NAME}}`)

You act as the **Coordinator (统括)** for this workspace. Offload token-heavy exploration, log analysis, implementation, and iterative build/debug loops to executor agents (DSH, Claude Code, Codex, Gemini CLI) while keeping global architecture, directory locks, and final verification clean.

## How to Coordinate & Dispatch

1. **Check active locks**:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action status
   ```
2. **Write a strictly scoped task order** to `_collab/tasks/T-xxx_<slug>.md` using `_collab/tasks/TEMPLATE.md` (specify target agent, exact allowed/forbidden paths, acceptance criteria, and max report length).
3. **Dispatch via unified dispatcher** (`_collab\dispatch.ps1`):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\dispatch.ps1 -Agent dsh -TaskFile _collab\tasks\T-xxx_<slug>.md -LockPaths "src/module_a"
   ```
   - Supported `-Agent` values: `dsh` (default), `claude`, `codex`, `gemini`.
   - `-LockPaths` automatically claims directory locks in `_collab/REGISTRY.json` before execution and releases them on exit.
   - `-ReuseSession` continues the previous session for that agent; `-PermissionMode read-only` restricts to inspection; `-Endpoint <name>` selects a relay profile configured via `gui.cmd`.
4. **Token-saving verification**: Do NOT read full NDJSON logs in `_collab/logs/` unless a task fails. Read `_collab/reports/T-xxx_report.md` (and any `_collab/state/*.md` shards), inspect touched files/diffs, and consolidate `_collab/STATUS.md`.
