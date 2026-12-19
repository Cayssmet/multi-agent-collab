# DeepSeek Flash Executor (`v1.1.0`) — Linux/SSH + MCP Edition

**English** | [简体中文](README.zh-CN.md)

> **Branch note**: This `linux-ssh-mcp` branch is the clean **Linux/SSH + MCP-only** edition of `multi-agent-collab` — pure POSIX shell + Python, with **no `.ps1`, `.cmd`, or `.exe` files**. The Windows PowerShell / WPF Control Center edition lives on the [`main` branch](https://github.com/Cayssmet/multi-agent-collab/tree/main).

A zero-dependency, Python 3.9+ standard-library local **MCP (Model Context Protocol)** worker for Antigravity on **Linux (including Remote-SSH)**, macOS, and any POSIX shell. It pairs **Gemini as the Lead Architect & Orchestrator** with **DeepSeek V4.1 Flash (`deepseek-flash`)** as the execution worker: Gemini plans, scopes, and verifies; DeepSeek Flash writes code, edits files, runs tests, and reports back through MCP over stdio JSON-RPC 2.0.

---

## 1. What's New in v1.1.0

1. **True parallel execution**: tool calls are dispatched through a `ThreadPoolExecutor` with a thread-safe `stdout` lock, so multiple `deepseek_execute_task` / `deepseek_quick_ask` calls issued in the same Orchestrator turn run concurrently instead of blocking in a serial queue.
2. **Always-on orchestration rule**: `rules/AGENTS.md` ships with YAML frontmatter (`trigger: always_on`) so the Orchestrator/Executor delegation protocol activates automatically in every conversation once the plugin is enabled.
3. **Write sandbox + Git delta & scope auditing**:
   - `write_file` / `edit_file` are confined to `workdir` and, when supplied, `allowed_paths`;
   - sensitive paths (`~/.gemini/config/deepseek_secret.json`, `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.kube`, OAuth/token files, `/etc/shadow`) are blocked for reads, writes, listing, and search;
   - `run_shell` strips `DEEPSEEK_API_KEY` from the child environment and works with `bash -lc` on POSIX (or PowerShell on Windows);
   - Git state is snapshotted before and after each task, reporting **Git Changed Files (Delta)** (including shell-made edits) and flagging out-of-scope changes with `[SCOPE VIOLATION]` when `allowed_paths` is set.
4. **Reasoning-model compatibility**: `reasoning_content` is preserved across multi-turn tool-call history, so reasoning models work without protocol errors.
5. **Stateful rework with `resume_task_id`**: an in-memory LRU cache keeps the latest 24 task sessions. Every report returns a `Task ID`; pass it back as `resume_task_id` to continue the same worker conversation with full context (and optionally upgrade `model`, e.g. to `deepseek-v4-pro`, for harder fixes).

---

## 2. Installation (Linux / macOS / Remote-SSH)

```bash
git clone -b linux-ssh-mcp https://github.com/Cayssmet/multi-agent-collab.git
cd multi-agent-collab
chmod +x install.sh
./install.sh --test
```

You can also install from a release archive (`tar -xzf deepseek-executor-v1.1.0.tar.gz && cd deepseek-executor && chmod +x install.sh && ./install.sh --test`).

`install.sh`:

- verifies `python3` >= 3.9;
- copies the plugin into `~/.gemini/config/plugins/deepseek-executor/` (`plugin.json`, `README.md`, `rules/AGENTS.md`, `scripts/deepseek_mcp_server.py`, and `tests/test_mcp_server.py`);
- writes a portable `mcp_config.json` pointing at the installed `scripts/deepseek_mcp_server.py` using the resolved `python3`;
- creates `~/.gemini/config/deepseek_secret.json` (mode `0600`) from a template when missing, and never overwrites an existing secret;
- with `--test`, runs the full offline self-test suite (`7/7` tests).

`./install.sh --help` shows usage; unknown flags exit with code `2`.

### Manual MCP configuration

The portable template in the repository root uses `python3` and a relative script path:

```json
{
  "mcpServers": {
    "worker": {
      "command": "python3",
      "args": [
        "scripts/deepseek_mcp_server.py"
      ]
    }
  }
}
```

---

## 3. Configuration

### Secret file (`chmod 600`)

On first install, `~/.gemini/config/deepseek_secret.json` is created with mode `0600`:

```json
{
  "api_key": "sk-...",
  "base_url": "https://api.deepseek.com",
  "model": "deepseek-flash"
}
```

Restrict it yourself if you create it manually:

```bash
mkdir -p ~/.gemini/config
chmod 600 ~/.gemini/config/deepseek_secret.json
```

### Environment variables

Environment variables take precedence over the secret file (empty/unset variables fall back to the file):

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `DEEPSEEK_API_KEY` | — (required) | DeepSeek API key |
| `DEEPSEEK_BASE_URL` | `https://api.deepseek.com` | OpenAI-compatible API base URL |
| `DEEPSEEK_MODEL` | `deepseek-flash` | Default model ID |
| `DEEPSEEK_MAX_CONCURRENCY` | `8` (clamped `1`–`32`) | Parallel MCP tool-call workers |

Example:

```bash
export DEEPSEEK_API_KEY="sk-..."
export DEEPSEEK_MODEL="deepseek-flash"
```

---

## 4. Exposed MCP Tools & Parameters

### `deepseek_execute_task`

Autonomous multi-step coding worker with filesystem + shell tools.

| Parameter | Type | Required | Notes |
| :--- | :--- | :--- | :--- |
| `task` | string | yes | Concrete implementation/rework instructions, target files, acceptance checks |
| `workdir` | string | yes | Absolute workspace directory; must exist and be a directory |
| `allowed_paths` | string[] | no | Relative/absolute paths inside `workdir` that writes are restricted to; also audited via Git status |
| `context_files` | string[] | no | Up to 10 key files preloaded into the prompt |
| `resume_task_id` | string | no | Previous `Task ID` to continue the same worker session (must match original `workdir`) |
| `allow_shell` | boolean | no | Enable `run_shell` (default `true`; inherited on resume) |
| `max_steps` | integer | no | Internal tool-call loop limit, `1`–`50` (default `25`) |
| `model` | string | no | Model ID; defaults to configured model (`deepseek-flash`), e.g. `deepseek-v4-pro` |

Internal worker tools: `list_dir`, `search_files`, `read_file`, `write_file`, `edit_file`, `run_shell`.

The report includes `Task ID`, model, status, step count, elapsed time, token usage, allowed paths, direct writes, Git delta, scope audit result, and the worker's final summary.

### `deepseek_quick_ask`

Single-shot text/code/data generation with no filesystem or shell access.

| Parameter | Type | Required | Notes |
| :--- | :--- | :--- | :--- |
| `prompt` | string | yes | Prompt text sent to DeepSeek |
| `system` | string | no | Optional system instruction |
| `model` | string | no | Model ID (defaults to configured model) |

---

## 5. Usage Workflow

1. Enable **DeepSeek Flash Executor** under **Antigravity → Plugins → Installed** (or reload MCP servers after installation).
2. Keep planning, decomposition, review, and verification with Gemini; delegate implementation to DeepSeek Flash via `deepseek_execute_task`.
3. Pass `allowed_paths` for scoped subtasks and launch independent subtasks **in parallel** in a single Orchestrator turn.
4. Review the report's **Git Changed Files (Delta)** and **Scope Audit**, inspect `git diff`, and run independent verification.
5. On failures, pass the previous `Task ID` as `resume_task_id` with the exact failure output; optionally upgrade `model` for hard fixes.

### Antigravity Remote-SSH reload tip

After installing or updating the plugin on a remote Linux host, run **Command Palette → Developer: Reload Window** (or reload the MCP servers) in Antigravity so the new `~/.gemini/config/plugins/deepseek-executor/mcp_config.json` and always-on rule are picked up. Ensure `python3` (>= 3.9) is on the remote host's `PATH` and the API key/secret file exists on that host — the MCP server runs remotely, not on your local machine.

---

## 6. Testing & Uninstall

Run the offline test suite directly from the repository:

```bash
python3 tests/test_mcp_server.py -v
```

The suite covers write sandboxing and `allowed_paths`, sensitive-path blocking and shell env sanitization, Git delta/scope audit, `reasoning_content` preservation and `resume_task_id` rework, true parallel stdio JSON-RPC execution, rules frontmatter, and the Linux-only tree / LF line-ending guard (`7/7` tests, no network required).

Uninstall:

```bash
./install.sh --uninstall
```

This removes `~/.gemini/config/plugins/deepseek-executor/` and **preserves** `~/.gemini/config/deepseek_secret.json`. You can also disable the plugin in **Antigravity → Plugins → Installed**.

---

## 7. Security Boundaries

- **Write sandbox**: `write_file` / `edit_file` cannot write outside `workdir`, and must stay within `allowed_paths` when provided. Attempts return an explicit `write denied` error.
- **Sensitive paths blocked**: reads, writes, directory listing, and search refuse `~/.gemini/config/deepseek_secret.json`, `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.kube`, Gemini OAuth/token/secret filenames, and `/etc/shadow` / `/etc/gshadow` on POSIX.
- **Credential hygiene**: shell commands run with `DEEPSEEK_API_KEY` removed from the environment; the secret file is created with `chmod 600` and is never copied into the repository or logs.
- **Dangerous shell guard**: obviously destructive commands (`rm -rf /`, `mkfs`, `shutdown`, `reboot`, fork bombs) are rejected; `run_shell` has a timeout (default `60s`, max `180s`) and `allow_shell: false` disables shell execution.
- **Scope auditing**: out-of-scope Git changes are flagged as `[SCOPE VIOLATION]` in the task report for Orchestrator review.
- **Not a container jail**: `allowed_paths` and path checks constrain the worker's file tools and are audited through Git, but `run_shell` runs as your OS user. Use OS accounts, containers, or `allow_shell: false` when stronger isolation is required.

---

## 8. Repository Layout

```text
.
├── plugin.json                    # Antigravity plugin manifest (v1.1.0)
├── mcp_config.json                # Portable MCP server template
├── install.sh                     # Linux/macOS installer (--test, --uninstall)
├── rules/AGENTS.md                # Always-on orchestrator/executor protocol
├── scripts/deepseek_mcp_server.py # Zero-dependency MCP stdio server
├── tests/test_mcp_server.py       # Offline unit + stdio integration tests
├── README.md                      # English documentation
├── README.zh-CN.md                # Simplified Chinese documentation
├── CHANGELOG.md                   # Release history
└── LICENSE                        # MIT License
```

## License

MIT — see [LICENSE](LICENSE).
