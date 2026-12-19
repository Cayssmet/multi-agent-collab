# Multi-Agent Collab (`v3.1.1`)

**English** | [简体中文](README.zh-CN.md)

> **Linux / macOS / Remote-SSH Edition**: This `main` branch is the **Windows PowerShell + Fluent WPF Control Center** edition (`multi-agent-collab`). If you are on **Linux, macOS, or Antigravity Remote-SSH** and want a pure POSIX + zero-dependency Python DeepSeek MCP executor (no `.ps1`/`.cmd`/`.exe`), switch to the [`linux-ssh-mcp` branch](https://github.com/Cayssmet/multi-agent-collab/tree/linux-ssh-mcp).

Safely run **multiple parallel AI coding sessions** and **multi-agent workflows** (**Antigravity**, **DeepSeek Harness / DSH**, **Claude Code**, **Codex CLI**, **Cursor**, **Gemini CLI**) in the same Windows workspace without file overwrites, context blowups, or chaotic deployments.

---

## 1. What It Solves (Purpose)

When running multiple AI conversations or combining a high-reasoning Coordinator with fast/low-cost Executor agents in one repository, four problems immediately appear:

1. **Concurrent write collisions**: Two sessions edit the same file or overwrite shared status notes.
   - **Solved by**: Windows named-`Mutex` + atomic `File.Replace` directory locks in `_collab/REGISTRY.json`, canonical path-traversal protection, `ownerToken` verification, and per-session state shards (`_collab/state/<session>.md`).
2. **Agents wandering outside task scope**: An executor modifies unrelated modules.
   - **Solved by**: Automatic prompt scope injection + post-execution `git status --porcelain` diff auditing (exits with code `5` and prints `[SCOPE VIOLATION]` on out-of-scope edits).
3. **Coordinator context bloat**: Dumping raw executor logs destroys the Coordinator's token budget.
   - **Solved by**: Enforced `-MaxOutputChars` stdout truncation (default `3000` chars) with full transcripts archived under `_collab/logs/`, plus strict ≤ 40-line execution reports.
4. **Fragmented deployment & config**: Separate scripts for installing, bootstrapping, configuring relay APIs, checking locks, and diagnosing CLIs.
   - **Solved by**: **One root entrypoint (`setup.cmd`)** launching a native **Fluent WPF Control Center** (`EN / 中文` + `Light / Dark` theme) or full CLI subcommands.

---

## 2. Installation

### Option A — One-Click Control Center (Recommended)

1. Download and extract `multi-agent-collab-v3.1.1.zip` (or clone this repo).
2. **Double-click `Setup.exe`** (native icon launcher, zero console flash, crisp Per-Monitor V2 HiDPI borderless window) or **`setup.cmd`** in the folder root.
3. In the **Deploy & Setup** tab:
   - Click **Refresh** to scan for **Antigravity**, **Claude Code**, **Codex CLI**, and **Cursor**, then click **Install / Update Selected** (Antigravity installs both the skill and an always-on global rule `rules/AGENTS.md` so new conversations auto-sync `_collab/` without manual reminders).
   - In **Initialize Project Workspace**, pick your project folder, choose **Dispatch Policy** (`Balanced` sync-first vs `Quota-Saver` ≥3-file offload to DSH/relay), optionally check **Also write CLAUDE.md & Cursor rule**, and click **Initialize Workspace**.

> Top-right header buttons toggle **`EN / 中文`** and **`Light / Dark`** instantly; preferences are saved to `%USERPROFILE%\.dsh\multi-agent-ui.json`. First run automatically follows your Windows UI language.

### Option B — Unified CLI (`setup.cmd <subcommand>`)

```powershell
# Install globally to all detected agent hosts (Antigravity / Claude / Codex / Cursor)
.\setup.cmd install -AllDetected

# Or install to specific hosts
.\setup.cmd install -Targets antigravity,claude,codex,cursor

# Check environment & agent CLI health
.\setup.cmd doctor

# Bootstrap a workspace (full Coordinator + Executor mode)
.\setup.cmd init -TargetDir "C:\work\my-project" -Mode full -Language en

# Bootstrap a lightweight single-agent parallel-session workspace (e.g., DSH-only multi-tab)
.\setup.cmd init -TargetDir "C:\work\my-project" -Mode multi-session -Language en
```

### Option C — Open Agent Skills Package (`agensi-multi-agent-collab-v3.1.1.zip`)

For Open Agent Skills registries (such as Agensi.io) or manual skill drops into `.claude/skills/`, `.codex/skills/`, or `.cursor/skills/`, use the dedicated POSIX-compliant, zero-binary `agensi-multi-agent-collab-v3.1.1.zip` bundle containing `multi-agent-collab/SKILL.md`, `LICENSE`, `assets/app.ico`, `scripts/`, and `templates/`.

---

## 3. Usage

### Control Center Tabs (`setup.cmd`)

| Tab | Capabilities |
| :--- | :--- |
| **Deploy & Setup** | Detect, install, update, or uninstall across Antigravity / Claude Code / Codex / Cursor; bootstrap any workspace folder with mode (`full` / `multi-session`), template language (`auto` / `en` / `zh`), `.gitignore` rules, standalone scripts, and optional Windows ACL fix. |
| **Endpoints & Models** | Keep `official` DSH as default or add custom relay profiles (`openai-completions`, `anthropic-messages`, `openai-responses`, `google-generative-ai`). API keys are encrypted at rest via **Windows DPAPI (`CurrentUser`)**. Click **Fetch Models** (TLS 1.2) to populate the editable Model ID dropdown and **Validate Schema** to test offline via `dsh --dump-config`. |
| **Collab Monitor** | Live read-only dashboard with **3-second auto-refresh**: displays `STATUS.md` last-modified timestamp & summary, active locks in `_collab/REGISTRY.json` (PID Alive/Dead, Paths, Task, Expiry), recent `_collab/*.md` & `HANDOFF_LOG.md` updates, 1-click **Force Release**, and **Run Test Suite**. |
| **Doctor** | One-click health check for PowerShell, WPF/DPAPI, Git, DSH CLI (with Windows Registry auto-discovery), DSH headless auth/relay status, Claude Code, Codex CLI, and Gemini CLI. |

### Everyday CLI Workflows

```powershell
# 1. Check active directory locks (strictly read-only)
.\setup.cmd locks -Workspace "C:\work\my-project" -Action status

# 2. Manually claim / renew / release a directory lock
.\setup.cmd locks -Workspace "C:\work\my-project" -Action claim -SessionId "coord-1" -Agent antigravity -Paths "src/core" -Task "T-001"
.\setup.cmd locks -Workspace "C:\work\my-project" -Action renew -SessionId "coord-1" -OwnerToken "<token>" -TtlMinutes 90
.\setup.cmd locks -Workspace "C:\work\my-project" -Action release -SessionId "coord-1" -OwnerToken "<token>"

# 3. Dispatch a scoped task order with automatic lock + post-run Git scope audit + output cap
.\setup.cmd dispatch -Agent dsh -Workspace "C:\work\my-project" -TaskFile "_collab\tasks\T-001_fix.md" -LockPaths "src/core" -MaxOutputChars 3000

# 4. Run full automated verification (including 10-round concurrent lock stress test & WPF smoke test)
.\setup.cmd test -ConcurrencyRounds 10

# 5. Build both GitHub Release & Agensi POSIX ZIPs into dist/
.\setup.cmd release -Format all
```

### Pure Single-Agent Multi-Session Mode (`-Mode multi-session`)

If you only use one agent (for example, opening 2–3 parallel DSH or Claude Code chats in the same folder), initialize with `-Mode multi-session`. It deploys only `AGENTS.md` (with ready-to-run lock commands), `_collab/lock_manager.ps1`, `_collab/REGISTRY.json`, `_collab/state/`, `_collab/STATUS.md`, and `_collab/HANDOFF_LOG.md` — zero extra clutter.

---

## 4. Troubleshooting & Security Boundaries

- **DSH CLI not in `PATH`**: `doctor.ps1` and `adapters/dsh.ps1` automatically probe `DSH_CMD`, `PATH`, Windows Uninstall Registry (`DeepSeek Harness`), and common install locations.
- **DSH `windows-acl workspace grant failed (Win32 5)`**: Run `setup.cmd init -TargetDir "<workspace>" -FixWindowsAcl` (or check **Fix Windows ACL** in the Deploy tab) to grant explicit `FullControl` on the workspace, or pass `-PermissionMode danger-full-access` when explicitly approved.
- **DSH official headless auth fails**: Configure `DEEPSEEK_API_KEY` (environment variable or `%USERPROFILE%\.dsh\.env`), or enable GUI credential reuse in `%USERPROFILE%\.dsh\profiles\headless\cordis.patch.yml`, or switch to a relay profile in the **Endpoints & Models** tab.
- **Exit Code Reference**:
  - `0`: Success
  - `2`: Invalid arguments or fail-closed unsupported option (e.g., `gemini` + `read-only`, `codex`/`gemini` + `-ReuseSession`, path escaping workspace)
  - `3`: Lock conflict or `ownerToken` mismatch
  - `4`: Corrupt `_collab/REGISTRY.json` (fail-closed; file preserved untouched)
  - `5`: Post-run Git `[SCOPE VIOLATION]` (executor modified files outside `-LockPaths`)
- **Security & Privacy**:
  - API keys are encrypted locally using Windows DPAPI (`DataProtectionScope.CurrentUser`) in `%USERPROFILE%\.dsh\multi-agent-endpoints.json` and injected only into executor subprocess environments.
  - `_collab/logs/`, `_collab/sessions/`, `_collab/tmp/`, and `_collab/REGISTRY.json` are automatically added to target workspace `.gitignore` to prevent committing transient runtime state.
  - All ZIP releases use POSIX forward-slash (`/`) archive paths for cross-platform compatibility.
