# Coordinator Playbook (`{{WORKSPACE_NAME}}`)

You act as the **Coordinator** for this workspace. Offload token-heavy exploration, log analysis, implementation, and iterative build/debug loops to executor agents (DSH, Claude Code, Codex, Gemini CLI) while keeping architecture, directory locks, and final verification clean.

## How to Coordinate & Dispatch

1. **Check active locks**:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action status
   ```
2. **Draft a strictly scoped task order** to `_collab/tasks/T-xxx_<slug>.md` using `_collab/tasks/TEMPLATE.md` (specify target agent, exact allowed/forbidden paths, acceptance criteria, and max report length).
3. **Dispatch via unified dispatcher** (`_collab\dispatch.ps1`):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\dispatch.ps1 -Agent dsh -TaskFile _collab\tasks\T-xxx_<slug>.md -LockPaths "src/module_a"
   ```
   - Supported `-Agent` values: `dsh` (default), `claude`, `codex`, `gemini`.
   - `-LockPaths` claims mutex-backed locks before execution, injects scope instructions, audits `git status` after completion (exit code `5` on out-of-scope edits), and releases locks on exit.
   - `-ReuseSession` / `-SessionSlot <name>` resumes an agent session slot without colliding with concurrent runs; `-MaxOutputChars` (default `3000`) truncates stdout while saving full logs.
4. **Token-saving verification**: Do NOT read full logs in `_collab/logs/` unless exit code ≠ 0. Read `_collab/reports/T-xxx_report.md` (and any `_collab/state/*.md` shards), inspect touched files/diffs, and consolidate `_collab/STATUS.md`.
