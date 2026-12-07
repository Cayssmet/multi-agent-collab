# Task Order: T-000 Project Context & History Export

- **Coordinator**: Lead Session
- **Target Agent**: Existing session with project history (or headless repo audit)
- **Permission Mode**: `workspace-write`
- **Report Path**: `_collab/reports/T-000_report.md`

## 1. Objective
Export your current understanding of `{{WORKSPACE_NAME}}` (progress, module layout, environment/toolchain facts, pitfalls, and prioritized next steps) into `_collab/STATUS.md` (or `_collab/state/<session>.md` if multiple sessions export concurrently) so the Coordinator can manage the project with minimal token overhead.

## 2. Allowed Modification Scope (Strict)
- **Allowed Paths**:
  - `_collab/STATUS.md` (or `_collab/state/<session>.md` during concurrent runs)
  - `_collab/reports/T-000_report.md`
  - `_collab/HANDOFF_LOG.md` (append at end only)
- **Forbidden**:
  - All other code, scripts, config, or log directories

## 3. Required Sections (Keep ≤ 150 lines total)
1. **Goal & Current Stage**: What works now, verified milestones, and the primary current blocker.
2. **Module Map (Active vs Archived)**: Key directories, entry points, and which ones are active vs archived/temp.
3. **Environment & Key Commands**: Language/toolchain versions, build/test commands, ports, or hardware constraints.
4. **Known Pitfalls & Hard Constraints**: High-risk mistakes and files/settings that must not be broken.
5. **Prioritized Next Steps**: Top 3–6 tasks labeled by suggested executor vs coordinator decision.

## 4. Acceptance Criteria
- [ ] Status exported accurately with zero secrets/keys leaked (≤ 150 lines).
- [ ] `_collab/reports/T-000_report.md` created (≤ 40 lines: sources, blind spots, suggested `T-001`).
- [ ] Completion entry appended to `_collab/HANDOFF_LOG.md`.
