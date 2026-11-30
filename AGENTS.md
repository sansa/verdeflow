# Agent guidance

When asked to start tracked work, create or find a GitHub issue, or create a branch, use [github-start-work](.agents/skills/github-start-work/SKILL.md). The shared human-readable rules are in [GitHub work-start convention](doc/contributing/GITHUB_WORKFLOW.md). Ordinary file edits do not require an issue or branch unless the contributor asks for that workflow.

The documents under `doc/prototype/` describe the earlier VerdeFlow codebase. Treat them as historical references, not instructions for this repository.

Before changing code, read [Project status](doc/PROJECT_STATUS.md) and the relevant application README. The status document records the current implementation, checks, open work, and decisions shared across Codex, Claude, Cursor, Grok, and human contributors. Include a `doc/PROJECT_STATUS.md` update in every implementation commit, recording the new state, checks run, and next work; after committing, verify it is current before proceeding. Update the relevant README when its description changes. Do not assume an AI tool has read these files automatically.
