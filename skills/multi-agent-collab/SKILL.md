---
name: multi-agent-collab
description: "Coordinate parallel AI coding sessions and multi-agent workflows (Antigravity, DeepSeek Harness/DSH, Claude Code, Codex, Cursor, Gemini CLI) in one Windows workspace: mutex-backed directory locks in _collab/REGISTRY.json, post-run Git scope auditing, token output budgets, bilingual workspace bootstrapping, environment doctor, and a native Fluent WPF Control Center (EN/zh-CN, Light/Dark) with DPAPI-encrypted relay APIs."
license: MIT
compatibility: "Windows 10/11 with PowerShell 5.1+, .NET WPF & DPAPI, and optional Git for post-run scope auditing. Works with Antigravity, DeepSeek Harness (DSH), Claude Code, Codex CLI, Cursor, and Gemini CLI."
metadata:
  author: Cayssmet
  version: "3.1.1"
  repository: "https://github.com/Cayssmet/multi-agent-collab"
---

# Multi-Agent & Multi-Session Collaboration

Use this skill to act as the **Coordinator** while orchestrating parallel AI coding sessions in the same Windows workspace and delegating token-heavy exploration, log analysis, repetitive edits, and build/debug loops to executor agents (**DeepSeek Harness / DSH**, **Claude Code**, **Codex CLI**, **Gemini CLI**).

## Bundled Scripts & Transparent Capability Declaration

All helper scripts live in `<skill-dir>\scripts\` (standard Windows PowerShell 5.1+, zero external runtime dependencies):

| Script | Purpose | Local / Network Access |
| :--- | :--- | :--- |
| `control_center.ps1` | Native Fluent WPF Control Center (`EN / 中文`, `Light / Dark`, 4 tabs: Deploy & Setup, Endpoints & Models, Workspace Locks, Doctor). Persists UI preferences to `%USERPROFILE%\.dsh\multi-agent-ui.json`. | Reads/writes `%USERPROFILE%\.dsh\` (API keys encrypted via Windows DPAPI `CurrentUser`). Optional HTTPS `GET` (TLS 1.2) to user-entered relay `/models` endpoint only when clicking **Fetch Models**. |
| `cli.ps1` | Unified CLI router invoked by root `setup.cmd` (`gui`, `endpoints`, `install`, `init`, `doctor`, `locks`, `dispatch`, `test`, `release`, `help`). | Local script dispatch only. |
| `install_plugin.ps1` | Multi-host installer/updater/uninstaller for Antigravity (`~/.gemini/config/plugins/`), Claude Code (`~/.claude/skills/`), Codex (`~/.codex/skills/`), and Cursor (`~/.cursor/skills/`). | Local file copy/cleanup under user home agent config directories only. |
| `init_collab.ps1` | Bootstraps `_collab/` (`STATUS.md`, `REGISTRY.json`, `state/`, `HANDOFF_LOG.md`, `tasks/`, `reports/`) and `AGENTS.md` using bilingual templates (`templates/en/` or `templates/zh-CN/`). Appends runtime paths to `.gitignore`. | Local workspace writes only; optional `-FixWindowsAcl` modifies target workspace NTFS ACL when explicitly requested. |
| `lock_manager.ps1` | Mutex-backed directory lease manager for `_collab/REGISTRY.json` (`status`, `claim`, `check`, `renew`, `release`). Uses Windows named `Mutex` + atomic `File.Replace` and fails closed (exit `4`) on corrupt JSON. | Local workspace `_collab/REGISTRY.json` only (`status` and `check` are strictly read-only). |
| `dispatch.ps1` + `adapters/*.ps1` | Unified executor dispatcher (`dsh`, `claude`, `codex`, `gemini`) with automatic lock claim/release (`-LockPaths`), prompt scope injection, post-run `git status --porcelain` scope audit (exit `5` on violation), session slot isolation, and stdout truncation (`-MaxOutputChars`, default `3000`). | Invokes local agent CLI subprocesses; API keys are decrypted in-memory via DPAPI and passed only to the child subprocess environment for the user-selected endpoint. |
| `doctor.ps1` | Read-only environment health check (PowerShell, WPF/DPAPI, Git, DSH CLI via PATH/env/Windows Uninstall Registry, DSH headless auth/relay status, Claude/Codex/Gemini CLIs). | Read-only local probes and read-only Uninstall Registry lookup for DeepSeek Harness install path. |
| `config_gui.ps1` & `run_dsh.ps1` | Backward-compatible shims delegating to `control_center.ps1 -InitialTab endpoints` and `dispatch.ps1 -Agent dsh`. | Same as target scripts. |

Never ask users to paste raw API keys into chat, repository files, or `_collab/`.

## Workflow 1: Bootstrap a Workspace

1. Initialize `_collab/` and `AGENTS.md` (safe by default: skips existing files unless `-Force` is passed):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\init_collab.ps1" -TargetDir "<workspace-root>" -Language auto
   ```
   - `-Language auto|en|zh`: `auto` follows the Control Center UI preference (`~/.dsh/multi-agent-ui.json`) or Windows UI culture (`zh*` -> Chinese templates, otherwise English templates).
   - `-DispatchPolicy balanced|quota-saver`: `balanced` (default) prioritizes automatic multi-session sync and dispatches on explicit keywords or heavy tasks (>5 files); `quota-saver` proactively offloads ≥3-file edits, boilerplate, and build/test loops to DSH/relay executors.
   - `-WriteIdeRules`: also writes lightweight `CLAUDE.md` and `.cursor/rules/multi-agent-collab.mdc` (`alwaysApply: true`) so Claude Code and Cursor sessions auto-activate without manual reminders.
   - `-Mode full` (default): full Coordinator + Executor layout (`AGENTS.md`, `STATUS.md`, `HANDOFF_LOG.md`, `REGISTRY.json`, `state/`, `tasks/`, `reports/`).
   - `-Mode multi-session`: lightweight single-agent parallel conversation layout (`AGENTS.md` with built-in `lock_manager.ps1` commands + `_collab/lock_manager.ps1` + `REGISTRY.json` + `state/` + `STATUS.md` + `HANDOFF_LOG.md`, without `GEMINI.md` or external adapters).
   - `-IncludeGeminiRule`: also write `GEMINI.md` (only needed when teammates do not install the global plugin).
   - `-FixWindowsAcl`: explicitly grant workspace `FullControl` to resolve Windows DSH sandbox `Win32 5` ACL errors.
2. If the user already has project context inside an open desktop agent GUI (e.g. DSH Desktop), ask them to paste:
   > Please execute `_collab/tasks/T-000_context_export.md` strictly, update `_collab/STATUS.md` (or `_collab/state/<session>.md` if concurrent), write `_collab/reports/T-000_report.md`, and append `_collab/HANDOFF_LOG.md`.

## Workflow 2: Multi-Session Coordination (Preventing Collisions)

Before modifying files or running parallel tasks in the same workspace:
1. Check active locks (strictly read-only):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\lock_manager.ps1" -Workspace "<workspace-root>" -Action status
   ```
2. Claim non-overlapping paths (or pass `-LockPaths` to `dispatch.ps1`, which claims with a unique `ownerToken`, injects scope rules, runs a post-run Git scope audit returning exit `5` on violations, and releases automatically in `finally`):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\lock_manager.ps1" -Workspace "<workspace-root>" -Action claim -SessionId "coord-main" -Agent antigravity -Role coordinator -Paths "src/module_a" -Task "T-001"
   ```
   - Exit `3` = lock conflict or owner token mismatch (stop and choose non-overlapping paths).
   - Exit `4` = corrupt `REGISTRY.json` (fail-closed; inspect and fix before proceeding).
   - Save `OWNER_TOKEN=<tok>` from output to `renew` or `release` your lock (`-Force` is reserved for recovering crashed sessions).
3. Under concurrent sessions, write executor status shards to `_collab/state/<session>.md` and reports to `_collab/reports/T-xxx_report.md`; only the Coordinator consolidates `_collab/STATUS.md`.

## Workflow 3: Scope & Dispatch to Any Executor Agent

1. Read `<workspace-root>\_collab\STATUS.md`.
2. Draft a strictly scoped task order `<workspace-root>\_collab\tasks\T-xxx_<slug>.md` (declaring exact allowed paths, acceptance criteria, and ≤ 40-line report cap).
3. Dispatch via `dispatch.ps1`:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\dispatch.ps1" -Agent dsh -Workspace "<workspace-root>" -TaskFile "_collab\tasks\T-xxx_<slug>.md" -LockPaths "src/module_a"
   ```
   - `-Agent dsh|claude|codex|gemini`: defaults to `dsh`. Note: `gemini` fails closed on `-PermissionMode read-only` (exit `2`), and `codex`/`gemini` fail closed on `-ReuseSession`/`-SessionId` (exit `2`).
   - `-ReuseSession` / `-SessionSlot <name>`: isolate concurrent session files under `_collab/sessions/<agent>_<slot>_session.json`.
   - `-MaxOutputChars <N>`: defaults to `3000`; stdout is truncated to protect Coordinator context while full output is archived under `_collab/logs/`.
   - `-PermissionMode read-only|workspace-write|danger-full-access`: default `workspace-write`; use `danger-full-access` only with explicit user confirmation.
   - `-AddDir <paths>` (DSH): allow extra directories under `workspace-write`.
   - `-Endpoint <official|profile-name>` (DSH): override active channel configured in Control Center.
   - `-DryRun`: inspect resolved CLI, endpoint, and arguments without launching the executor.

## Workflow 4: Token-Saving Verification

1. **Do NOT read full logs** under `_collab/logs/` unless exit code ≠ 0.
2. Read `_collab/reports/T-xxx_report.md` (and any `_collab/state/*.md` shards) and inspect only touched files or `git diff`.
3. Consolidate `_collab/STATUS.md` (keep ≤ 150 lines) and confirm all temporary locks are released.

## Control Center & Troubleshooting

- **Launch Control Center**: Double-click `setup.cmd` or run `powershell -STA -File "<skill-dir>\scripts\control_center.ps1"`. Supports instant `EN / 中文` and `Light / Dark` switching, multi-host global installation, workspace initialization, DPAPI-protected relay APIs with one-click **Fetch Models**, live lock inspection/force-release, and environment Doctor diagnostics.
- **Environment Diagnostics**: Run `powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\doctor.ps1"` (or `setup.cmd doctor`).
- **DSH `windows-acl workspace grant failed (Win32 5)`**: Offer `init_collab.ps1 -TargetDir "<workspace-root>" -FixWindowsAcl` or (with explicit user confirmation) `-PermissionMode danger-full-access`.
- **DSH headless official auth**: Set `DEEPSEEK_API_KEY` (env or `~/.dsh/.env`) or enable GUI credential reuse (`credentials`, `authorization`, `deepseek-account` -> `disabled: false`) in `~/.dsh/profiles/headless/cordis.patch.yml`.
