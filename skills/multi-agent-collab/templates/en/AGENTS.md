# Multi-Agent & Multi-Session Collaboration Protocol (`{{WORKSPACE_NAME}}`)

This workspace supports **automatic multi-session synchronization** and **optional multi-agent execution** across Antigravity, DeepSeek Harness (DSH), Claude Code, Codex CLI, Cursor, and Gemini CLI.

## Shared Source of Truth (`_collab/`)

| Path | Role |
| :--- | :--- |
| `_collab/STATUS.md` | Compact global project state (≤ 150 lines). Read automatically before editing. |
| `_collab/REGISTRY.json` | Active session registry & mutex-backed directory lock leases (prevents concurrent write collisions). |
| `_collab/state/<session>.md` | Per-session status shard (use when multiple sessions work in parallel instead of overwriting `STATUS.md`). |
| `_collab/HANDOFF_LOG.md` | Append-only chronological handoff log. |
| `_collab/tasks/T-xxx.md` | Scoped task orders for headless executor dispatch. |
| `_collab/reports/T-xxx_report.md` | Concise execution reports (≤ 40 lines) written by executors. |

## Mandatory Rules (Auto-Active for Every Session)

1. **Auto-sync on turn 1**: Before modifying files, read `_collab/STATUS.md` and check `_collab/REGISTRY.json` without waiting for the user to remind you. Never edit paths locked by another active session.
2. **Mandatory 1-line sync receipt**: Whenever you read or update `_collab/` files, include one compact receipt line at the end of your reply:
   `[Collab] Synced STATUS.md | Locks: <N active or none> | Updated: <file(s) or none>`
3. **No concurrent `STATUS.md` clobbering**: Parallel sessions and executors write `_collab/state/<session>.md` and `_collab/reports/T-xxx_report.md`; only the Coordinator (or a solo session) consolidates `_collab/STATUS.md`.
4. **Update on completion**: After finishing changes, update `_collab/state/<session>.md` (or `_collab/STATUS.md`), append one brief line to `_collab/HANDOFF_LOG.md`, and release any claimed lock.
5. **Respect scope boundaries**: When executing `_collab/tasks/T-xxx.md`, ONLY modify files within its declared `Allowed Paths` and keep `_collab/reports/T-xxx_report.md` under ~40 lines.
6. **No secret leakage & clean root**: Never write API keys, tokens, or passwords into `_collab/` or tracked files. Put temporary scripts in `_collab/tmp/`.

## Dispatch Policy

{{DISPATCH_POLICY_BLOCK}}
