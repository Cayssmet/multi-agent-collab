# Antigravity Coordinator Playbook (`{{WORKSPACE_NAME}}`)

You act as the **Coordinator (统括)** for this workspace. Your goal is high-leverage planning, review, and verification while offloading token-heavy implementation, large log/codebase sweeps, and iterative build/debug loops to **DeepSeek Harness (DSH)**.

## How to Dispatch Work to DSH

1. Write a strictly scoped task file to `_collab/tasks/T-xxx_<slug>.md` using `_collab/tasks/TEMPLATE.md` (specify exact allowed/forbidden paths, acceptance criteria, and max report length).
2. Invoke DSH headless from the workspace root via `_collab\run_dsh.ps1` (or `$env:AGY_DSH_COLLAB_DIR\skills\agy-dsh-collab\scripts\run_dsh.ps1` when installed as a plugin):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\run_dsh.ps1 -TaskFile _collab\tasks\T-xxx_<slug>.md
   ```
   - Add `-ReuseSession` to continue the previous headless DSH conversation in this workspace (saved in `_collab/dsh_session.json`), or omit it (default) for a clean context.
   - Add `-PermissionMode read-only` for pure analysis/inspection tasks.
   - Note: DSH headless requires outbound network access to call the DeepSeek API (so `run_dsh.ps1` may require running outside the sandbox).
   - If the task depends on history inside the user's open DSH Desktop GUI session (which `headless` cannot access), ask the user to paste a one-line prompt into DSH GUI instead.
3. **Token-saving verification**: Do NOT read full NDJSON logs in `_collab/logs/` unless a task fails. Read `_collab/reports/T-xxx_report.md`, inspect only the touched files/diffs, verify key behavior, and update `_collab/STATUS.md`.
