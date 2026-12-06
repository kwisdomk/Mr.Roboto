---
trigger: always_on
description: Log discovered bugs, review findings, and reliability issues with severities in ISSUES.md.
---

# Issue Logging Rule

Whenever a bug, security risk, reliability flaw, or code-review finding is discovered in this repository, record it in `ISSUES.md` at the repository root.

## Rules

1. **Log on discovery:** Add a new row under `## Open` in `ISSUES.md` using the next sequential ID (`ISS-NNN`), current date (`YYYY-MM-DD`), severity, affected file/component, concise factual description, and status (`Open`).
2. **Assign severity consistently:**
   - **Critical:** Data loss, security vulnerability, or complete breakage of core functionality.
   - **High:** Core download/resume/locking failure or silent incorrect output in common usage.
   - **Medium:** Edge-case bug, temp-file/resource leak, race condition, or degraded UX/performance.
   - **Low:** Minor polish, formatting/documentation issue, or low-impact edge case.
3. **Update on fix:** When an issue is fixed and verified, move its row from `## Open` to `## Resolved` with a concise resolution summary (and verification reference). Do not silently delete logged issues.
4. **Keep it lean:** One row per distinct issue; avoid duplicate entries or verbose prose.
