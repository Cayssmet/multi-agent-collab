# Changelog

All notable changes to **DeepSeek Flash Executor** are documented in this file.

## v1.1.0

### Added
- **True parallel execution** of MCP tool calls via `ThreadPoolExecutor` with a thread-safe `stdout` lock (`DEEPSEEK_MAX_CONCURRENCY`, default `8`, range `1`–`32`).
- **Write sandbox** for `write_file` / `edit_file`, confined to `workdir` and optional `allowed_paths`.
- **Sensitive-path blocklist** covering `~/.gemini/config/deepseek_secret.json`, `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.kube`, OAuth/token/secret filenames, and POSIX `/etc/shadow` / `/etc/gshadow`.
- **Git delta tracking and scope audit**: reports `Git Changed Files (Delta)` (including shell modifications) and flags out-of-scope changes with `[SCOPE VIOLATION]`.
- **Stateful rework** with `resume_task_id`: in-memory LRU cache for the latest 24 task sessions, optional `model` upgrade on resume, and concurrent-resume protection.
- **POSIX installer** `install.sh` with `--test` and `--uninstall`, automatic `chmod 600` secret template, and self-contained `mcp_config.json` generation for Linux/macOS/Remote-SSH.
- Bilingual documentation (`README.md`, `README.zh-CN.md`) and the `linux-ssh-mcp` branch guard test ensuring no `.ps1`/`.cmd`/`.exe` files and LF-only scripts/rules.

### Changed
- `rules/AGENTS.md` now uses `trigger: always_on` YAML frontmatter.
- `run_shell` sanitizes the child environment by removing `DEEPSEEK_API_KEY`.
- Orchestrator/Executor delegation protocol expanded with parallel subtask and in-session rework guidance.

### Fixed
- Preserved `reasoning_content` across multi-turn tool-call history for reasoning-model compatibility.
- Correct per-turn `workdir` validation on `resume_task_id` (mismatched workdir fails fast).

## v1.0.0

### Added
- Initial release: zero-dependency Python 3.9+ local MCP server over stdio JSON-RPC 2.0 for Antigravity.
- Tools `deepseek_execute_task` (autonomous multi-step worker with `list_dir`, `search_files`, `read_file`, `write_file`, `edit_file`, `run_shell`) and `deepseek_quick_ask`.
- Configuration via `~/.gemini/config/deepseek_secret.json` and `DEEPSEEK_API_KEY` / `DEEPSEEK_BASE_URL` / `DEEPSEEK_MODEL`.
- Offline unit and stdio integration test suite.
