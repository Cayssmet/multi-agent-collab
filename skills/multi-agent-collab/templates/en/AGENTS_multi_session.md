# Multi-Session Collaboration Protocol (`{{WORKSPACE_NAME}}`)

This workspace supports **multiple concurrent agent conversations** working in parallel on different modules. Every session must follow this collision-prevention protocol.

## Shared Directory (`_collab/`)

| Path | Role |
| :--- | :--- |
| `_collab/STATUS.md` | Global project status board (keep ≤ 150 lines). Read before acting; do not overwrite concurrently. |
| `_collab/REGISTRY.json` | Active session registry & mutex-backed directory locks (managed via `_collab/lock_manager.ps1`). |
| `_collab/state/<session-id>.md` | Per-session status shard to prevent concurrent overwrites of `STATUS.md`. |
| `_collab/HANDOFF_LOG.md` | Append-only chronological handoff log (append at end only). |
| `_collab/lock_manager.ps1` | Cross-process directory lock utility (`status` / `claim` / `renew` / `check` / `release`). |

## 4-Step Session Workflow

1. **Read status & inspect locks first**: Read `_collab/STATUS.md` and check active locks:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action status
   ```
2. **Claim paths before editing (stop on conflict)**: Pick a short session ID (e.g., `dsh-api`, `claude-ui`), claim your target paths, and record the printed `OWNER_TOKEN`:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action claim -SessionId "<session-id>" -Agent dsh -Paths "<dir1>","<dir2>" -Task "<short-summary>"
   ```
   - Exit code `3` (`[LOCK CONFLICT]`): another active session holds an overlapping path — **do NOT edit those files**.
   - Exit code `4` (`[LOCK ERROR]`): `REGISTRY.json` is corrupt (fail-closed protection) — stop and ask the user to inspect it.
   - To renew a long-running lock: `_collab\lock_manager.ps1 -Action renew -SessionId "<session-id>" -OwnerToken "<token>"`.
3. **Write sharded progress + append handoff log + 1-line sync receipt**:
   - Write your session summary, modified files, verification output, and open risks to `_collab/state/<session-id>.md` (≤ 40 lines).
   - Append one brief entry to `_collab/HANDOFF_LOG.md`.
   - Consolidate `_collab/state/*.md` into `_collab/STATUS.md` only when no other session is concurrently editing it (or when asked).
   - Include a 1-line sync receipt at the end of your reply: `[Collab] Synced STATUS.md | Locks: <N active or none> | Updated: <file(s) or none>`.
4. **Release lock with your owner token when done**:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File _collab\lock_manager.ps1 -Action release -SessionId "<session-id>" -OwnerToken "<token>"
   ```

## Hard Constraints
- Never write API keys, tokens, or passwords into `_collab/` or tracked source files.
- Never modify paths locked by another active session.
- Place temporary diagnostic scripts inside `_collab/tmp/` rather than the repository root.
