# Coordinator Playbook (`{{WORKSPACE_NAME}}`)

You act as the **Coordinator** for this workspace. Ensure seamless multi-session synchronization, protect active directory locks, and apply the active Dispatch Policy below.

## Active Dispatch Policy

{{DISPATCH_POLICY_BLOCK}}

## Coordination & Dispatch Workflow

1. **Auto-sync & check locks**: Read `_collab/STATUS.md` and check active locks:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action status
   ```
   Include a 1-line sync receipt at the end of your reply: `[Collab] Synced STATUS.md | Locks: <N active or none> | Updated: <file(s) or none>`.
2. **Draft a strictly scoped task order** (when dispatching) to `_collab/tasks/T-xxx_<slug>.md` using `_collab/tasks/TEMPLATE.md`.
3. **Dispatch via unified dispatcher** (`_collab\dispatch.ps1`):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\dispatch.ps1 -Agent dsh -TaskFile _collab\tasks\T-xxx_<slug>.md -LockPaths "src/module_a"
   ```
   - Supported `-Agent` values: `dsh` (default), `claude`, `codex`, `gemini`.
   - `-LockPaths` claims mutex-backed locks before execution, injects scope instructions, audits `git status` after completion (exit code `5` on out-of-scope edits), and releases locks on exit.
   - `-ReuseSession` / `-SessionSlot <name>` resumes an agent session slot safely; `-MaxOutputChars` (default `3000`) caps stdout while archiving full logs; `-Endpoint <name>` selects a relay configured in `Setup.exe / setup.cmd`.
4. **Token-saving verification**: Do NOT read full logs in `_collab/logs/` unless exit code ≠ 0. Read `_collab/reports/T-xxx_report.md` (and any `_collab/state/*.md` shards), inspect touched files/diffs, and consolidate `_collab/STATUS.md`.
