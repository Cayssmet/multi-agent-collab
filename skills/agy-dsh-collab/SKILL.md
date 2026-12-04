---
name: agy-dsh-collab
description: Orchestrate multi-agent collaboration between Antigravity (Coordinator) and DeepSeek Harness / DSH (Executor) in any workspace: initialize _collab/, draft strictly scoped task orders, dispatch dsh headless via run_dsh.ps1 with optional session reuse, and perform token-saving verification.
---

# Antigravity + DSH Multi-Agent Collaboration

Use this skill to act as the **Coordinator (统括)** while delegating heavy exploration, log analysis, repetitive edits, and build/debug loops to **DeepSeek Harness (DSH)** via `dsh headless`.

All helper scripts live alongside this skill:
- `scripts/init_collab.ps1` — bootstrap `_collab/` and `AGENTS.md` in any target workspace.
- `scripts/run_dsh.ps1` — cross-workspace `dsh headless` dispatcher (UTF-8 stdin, NDJSON log capture, optional session reuse, multi-protocol relay support).
- `scripts/config_gui.ps1` — native Windows WinForms GUI to configure/switch between `official` (default) and custom OpenAI/Anthropic/Gemini relay endpoints.

## Workflow 1: Bootstrap a Workspace

When the user asks to enable DSH collaboration in a workspace (or `_collab/STATUS.md` does not exist yet):

1. Run `init_collab.ps1` against the target workspace (safe by default: skips existing files unless `-Force` is passed):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\init_collab.ps1" -TargetDir "<workspace-root>"
   ```
   - Add `-IncludeGeminiRule` only if deploying standalone into a workspace for collaborators who do not have this plugin installed globally.
2. If the user already has project history in an open **DSH Desktop GUI** session (`headless` cannot read GUI chat history), ask them to paste this one-liner into DSH GUI first:
   > Please execute `_collab/tasks/T-000_context_export.md` strictly, update `_collab/STATUS.md`, write `_collab/reports/T-000_report.md`, and append `_collab/HANDOFF_LOG.md`.
3. Otherwise, dispatch `T-000_context_export.md` directly via `run_dsh.ps1` to audit the repository into `_collab/STATUS.md`.

## Workflow 2: Scope & Dispatch a Task Order

1. Read `<workspace-root>\_collab\STATUS.md` first.
2. Write a strictly scoped task order to `<workspace-root>\_collab\tasks\T-xxx_<slug>.md` using `_collab/tasks/TEMPLATE.md`:
   - State exact **Allowed** and **Forbidden** file paths (`允许修改范围`).
   - State concrete **Acceptance Criteria** (commands/tests to run).
   - Cap report length (`_collab/reports/T-xxx_report.md` ≤ 40 lines).
3. Dispatch via `run_dsh.ps1`:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\run_dsh.ps1" -Workspace "<workspace-root>" -TaskFile "_collab\tasks\T-xxx_<slug>.md"
   ```
   - **Options**:
     - `-ReuseSession`: continue the previous `headless` session saved in `_collab/dsh_session.json` (omit for a clean context).
     - `-PermissionMode <read-only|workspace-write|danger-full-access>`: defaults to `workspace-write`.
     - `-AddDir <path1>,<path2>`: allow extra physical directories under `workspace-write` (e.g., external toolchains like ESP-IDF or shared `.git`).
     - `-Endpoint <official|profile-name>`: override the active channel (`official` forces official DeepSeek; a profile name uses the relay saved in `~/.dsh/agy-dsh-collab-endpoints.json`; omitted defaults to `activeProfile` or `official`).
     - `-PatchFile <path>`: optional extra DSH `--patch` YAML file.
     - `-DshCmd <path>`: override DSH executable discovery (otherwise auto-discovers via `$env:DSH_CMD` → `dsh` on `PATH` → Windows Uninstall Registry → standard Windows install paths, so custom install locations work without manually passing `-DshCmd`).
     - `-DryRun`: verify resolved paths and arguments without launching DSH.
   - **Relay GUI**: When the user asks to configure or switch custom relay endpoints, launch `launch_gui.cmd` (or `powershell -STA -File "<skill-dir>\scripts\config_gui.ps1"`). Never ask the user to paste raw API keys into chat or repository files.
   - **Execution environment note**: `dsh headless` needs outbound network access to call the DeepSeek API and read/write access to `~/.dsh`, so invoking `run_dsh.ps1` may need to run outside a restricted network/filesystem sandbox.

## Workflow 3: Token-Saving Verification

1. **Do NOT read full NDJSON logs** under `_collab/logs/` unless `run_dsh.ps1` returns a non-zero exit code.
2. Read `_collab/reports/T-xxx_report.md` and inspect only the touched files or `git diff`.
3. Run key verification commands yourself if needed, then update `_collab/STATUS.md` (keep it ≤ 150 lines).

## Permission Selection & Windows ACL Troubleshooting

Choose the least-privileged `-PermissionMode` that fits the task:
- `read-only`: static codebase audits, log analysis, or inspection-only tasks.
- `workspace-write` (default): normal file edits and in-workspace builds/tests. Add `-AddDir <path>` when external toolchains (e.g., ESP-IDF) or shared `.git` directories are required.
- `danger-full-access`: only use **after explicit user confirmation** when sandboxing blocks required build tools or system commands.

If DSH reports `windows-acl workspace grant failed (Win32 5)` on Windows when running shell tools under `workspace-write`:
1. Explain to the user that Windows inherited folder permissions lack `WRITE_OWNER` needed by DSH's sandbox ACL grant, and offer to fix it once on the workspace root:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\init_collab.ps1" -TargetDir "<workspace-root>" -FixWindowsAcl
   ```
2. Or, if the user explicitly approves bypassing the sandbox for that run, re-dispatch with `-PermissionMode danger-full-access`.

## Troubleshooting DSH Headless Auth

If `run_dsh.ps1` fails with an authentication error, `dsh headless` ignores GUI credentials by default unless configured. Tell the user to pick one option:
1. **API Key**: set `DEEPSEEK_API_KEY` in environment or `~/.dsh/.env`.
2. **Reuse DSH Desktop GUI login**: edit `~/.dsh/profiles/headless/cordis.patch.yml` to replace `[]` with:
   ```yaml
   - id: credentials
     disabled: false
   - id: authorization
     disabled: false
   - id: deepseek-account
     disabled: false
   ```
