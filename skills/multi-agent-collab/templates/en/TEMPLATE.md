# Task Order: T-XXX <Short Title>

- **Coordinator**: Antigravity / Lead Session
- **Target Agent**: `dsh` (`dsh` / `claude` / `codex` / `gemini`)
- **Permission Mode**: `workspace-write` (or `read-only`)
- **Locked Paths**: `<path1>` (recorded in `_collab/REGISTRY.json` to prevent concurrent write collisions)
- **Report Path**: `_collab/reports/T-XXX_report.md`

## 1. Objective
(Clear description of the problem to solve or deliverable)

## 2. Allowed Modification Scope (Strict)
- **Allowed Paths**:
  - `<path1>`
  - `_collab/reports/T-XXX_report.md`
  - `_collab/state/<session>.md` (write shard during parallel runs instead of overwriting `STATUS.md`)
  - `_collab/HANDOFF_LOG.md` (append at end only)
- **Forbidden**:
  - Any source, config, or root file outside the list above

## 3. Steps & Requirements
1. Read `_collab/STATUS.md` and confirm `_collab/REGISTRY.json` has no overlapping lock conflict.
2. ...

## 4. Acceptance Criteria
- [ ] Command / test `<cmd>` passes
- [ ] Report written to `_collab/reports/T-XXX_report.md` (≤ 40 lines: outcome, exact modified files, verification command & output summary, open risks/blockers)
- [ ] Concise handoff entry appended to `_collab/HANDOFF_LOG.md`
