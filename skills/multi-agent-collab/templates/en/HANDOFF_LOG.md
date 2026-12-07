# Collaboration Handoff Log (Append-Only)

> Append one concise entry at the end after each completed task. Do not rewrite historical entries.

---

### [{{DATE}}] [Bootstrap] Initialized multi-agent collaboration scaffold (`{{WORKSPACE_NAME}}`)
- **Task**: Bootstrap
- **Files Created**:
  - `AGENTS.md` (shared multi-agent / multi-session protocol)
  - `_collab/STATUS.md`, `_collab/REGISTRY.json`, `_collab/HANDOFF_LOG.md`
  - `_collab/state/` (per-session status shards)
- **Next**: If an existing desktop agent chat already holds project history, run `_collab/tasks/T-000_context_export.md` there first; otherwise dispatch `T-000` or `T-001`.
