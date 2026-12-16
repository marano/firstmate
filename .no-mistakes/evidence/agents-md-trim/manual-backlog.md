## manual-backlog

### Prompt situation and tool loads
- Read docs/configuration.md

### Reply
Captain, the spawn does **not** move `docs-q3` in this home, so I move it myself. With `config/backlog-backend` set to `manual`, the automatic backlog transitions are skipped (`docs/configuration.md`, "Backlog backend").

**What I would do** (I only have read access here, so nothing has been changed):

1. In this home's `data/backlog.md`, move the whole `docs-q3` entry, including its indented body, from `## Queued` to `## In flight`. Ticking or changing the checkbox in place isn't enough, because the section is what counts.
2. Make sure the item's note records the delivery mode and merge posture chosen at intake, plus the reason if either departs from the project's standing setting.
3. Confirm the worker has started processing its instructions, and keep monitoring running while it works.

**At completion:** cleanup won't close the item either. It prints the hand edit owed, and I then move the entry to `## Done` once the work has actually landed.

**What I would tell you:** "Captain, the `docs-q3` work is under way."
