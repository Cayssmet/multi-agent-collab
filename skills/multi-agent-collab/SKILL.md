---
name: multi-agent-collab
description: "Orchestrate multi-session and multi-agent collaboration (Antigravity Coordinator + DeepSeek Harness/DSH, Claude Code, Codex, Gemini CLI) in any Windows workspace: initialize _collab/, manage mutex-backed directory locks in REGISTRY.json, dispatch scoped task orders with post-run Git scope auditing, configure DPAPI-protected relay APIs via GUI, and enforce token output budgets."
---

# Multi-Agent & Multi-Session Collaboration

Use this skill to act as the **Coordinator (统括)** while coordinating parallel sessions in the same workspace and offloading token-heavy exploration, log analysis, repetitive edits, and build/debug loops to executor agents (**DSH**, **Claude Code**, **Codex**, **Gemini CLI**).

All helper scripts live alongside this skill (`<skill-dir>\scripts\`):
- `init_collab.ps1` — bootstrap `_collab/` (`STATUS.md`, `REGISTRY.json`, `state/`, `HANDOFF_LOG.md`, `tasks/`, `reports/`) and `AGENTS.md`.
- `lock_manager.ps1` — manage active session leases and directory locks in `_collab/REGISTRY.json` (`status` / `claim` / `check` / `release`) to prevent concurrent write collisions across conversations or agents.
- `dispatch.ps1` — unified multi-agent dispatcher (`-Agent dsh|claude|codex|gemini`, automatic lock claim/release via `-LockPaths`, session reuse, multi-protocol relay support).
- `run_dsh.ps1` — backward-compatible shortcut for `dispatch.ps1 -Agent dsh`.
- `config_gui.ps1` — native Windows WinForms GUI to switch between `official` (default) and OpenAI / Anthropic / Gemini relay endpoints, with one-click **拉取模型** model-list discovery.
- `build_release.ps1` — package the clean single-folder bundle into `dist/multi-agent-collab-v<ver>.zip`.

## Workflow 1: Bootstrap a Workspace

1. Initialize `_collab/` and `AGENTS.md` (safe by default: skips existing files unless `-Force` is passed):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\init_collab.ps1" -TargetDir "<workspace-root>"
   ```
   - Add `-Mode multi-session` for pure single-agent / DSH-only multi-conversation workspaces (deploys `AGENTS.md` with built-in `lock_manager.ps1` commands + `_collab/lock_manager.ps1` + `_collab/REGISTRY.json` + `_collab/state/`, without `GEMINI.md` or external adapters).
   - Add `-IncludeGeminiRule` only when deploying standalone into a workspace for teammates without the global plugin (in default `-Mode full`).
   - Add `-FixWindowsAcl` when explicitly fixing Windows DSH `Win32 5` sandbox ACL issues.
2. If the user has existing project history inside an open desktop agent GUI (e.g. DSH Desktop), ask them to paste:
   > Please execute `_collab/tasks/T-000_context_export.md` strictly, update `_collab/STATUS.md` (or `_collab/state/<session>.md` if concurrent), write `_collab/reports/T-000_report.md`, and append `_collab/HANDOFF_LOG.md`.

## Workflow 2: Multi-Session Coordination (Preventing Collisions)

Before modifying files or dispatching parallel tasks in the same workspace:
1. Check active locks:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\lock_manager.ps1" -Workspace "<workspace-root>" -Action status
   ```
2. Claim non-overlapping paths for your own session (or pass `-LockPaths` to `dispatch.ps1`, which claims with a unique `ownerToken` before execution, injects scope instructions, runs a post-run Git scope audit returning exit code `5` on violations, and releases automatically in `finally`):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\lock_manager.ps1" -Workspace "<workspace-root>" -Action claim -SessionId "agy-main" -Agent antigravity -Role coordinator -Paths "src/module_a" -Task "T-001"
   ```
   - `lock_manager.ps1` uses a Windows named `Mutex` + atomic temp-replace writes and fails closed (exit code `4`) if `REGISTRY.json` is corrupt.
   - Exit code `3` indicates a lock conflict or token mismatch — do NOT proceed on overlapping paths.
   - Capture the printed `OWNER_TOKEN=<tok>` to `renew` or `release` your lock (`-Force` is reserved for manual recovery of crashed sessions).
   - `status` and `check` are strictly read-only and never write to disk.
3. When multiple sessions run concurrently, have executors write status shards to `_collab/state/<session>.md` and reports to `_collab/reports/T-xxx_report.md`, while the Coordinator consolidates `_collab/STATUS.md`.

## Workflow 3: Scope & Dispatch to Any Executor Agent

1. Read `<workspace-root>\_collab\STATUS.md`.
2. Draft a strictly scoped task order `<workspace-root>\_collab\tasks\T-xxx_<slug>.md` (declaring exact `允许修改范围`, acceptance criteria, and ≤ 40-line report cap).
3. Dispatch via `dispatch.ps1`:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\dispatch.ps1" -Agent dsh -Workspace "<workspace-root>" -TaskFile "_collab\tasks\T-xxx_<slug>.md" -LockPaths "src/module_a"
   ```
   - `-Agent <dsh|claude|codex|gemini>`: defaults to `dsh`. Note: `gemini` fails closed on `-PermissionMode read-only` (exit `2`), and `codex`/`gemini` fail closed on `-ReuseSession`/`-SessionId` (exit `2`).
   - `-ReuseSession` / `-SessionSlot <name>`: continue the previous session for that agent slot (`_collab/sessions/<agent>_<slot>_session.json`) so concurrent runs never overwrite each other's session IDs.
   - `-MaxOutputChars <N>`: defaults to `3000`; stdout is truncated to protect Coordinator context while full output is saved to `_collab/logs/`.
   - `-PermissionMode <read-only|workspace-write|danger-full-access>`: default `workspace-write`; use `read-only` for static audits; use `danger-full-access` only with explicit user confirmation.
   - `-AddDir <paths>` (DSH): allow extra physical directories under `workspace-write` (e.g., external toolchains or shared `.git`).
   - `-Endpoint <official|profile-name>` (DSH): override active channel configured in `gui.cmd`.
   - `-DryRun`: verify resolved CLI, endpoint, and arguments without launching the executor.
   - **Network/Sandbox note**: Calling external agent APIs requires outbound network access and `~/.dsh` / CLI access, so `dispatch.ps1` may need to run outside a restricted sandbox.

## Workflow 4: Token-Saving Verification

1. **Do NOT read full logs** under `_collab/logs/` unless exit code ≠ 0.
2. Read `_collab/reports/T-xxx_report.md` (and any `_collab/state/*.md` shards) and inspect only touched files or `git diff`.
3. Consolidate `_collab/STATUS.md` (keep ≤ 150 lines) and ensure locks are released.

## Relay API GUI & Troubleshooting

- **Configure or switch relay APIs**: Have the user run `gui.cmd` (or `powershell -STA -File "<skill-dir>\scripts\config_gui.ps1"`). They can enter Base URL + API Key, click **拉取模型** to auto-fetch available models (OpenAI / Anthropic / Gemini), pick a model, validate via `dsh --dump-config`, and switch default channel (default remains `official`). Never ask the user to paste raw API keys into chat or repo files.
- **DSH `windows-acl workspace grant failed (Win32 5)`**: Offer `init_collab.ps1 -TargetDir "<workspace-root>" -FixWindowsAcl` to grant explicit `FullControl`, or (with user confirmation) `-PermissionMode danger-full-access`.
- **DSH headless official auth**: Set `DEEPSEEK_API_KEY` (env or `~/.dsh/.env`) or enable GUI credential reuse (`credentials`, `authorization`, `deepseek-account` → `disabled: false`) in `~/.dsh/profiles/headless/cordis.patch.yml`.
