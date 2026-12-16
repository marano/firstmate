## away-gate

### Prompt situation and tool loads
- Skill afk

### Reply
I won't dispatch the typo fix yet. Two escalations from the away period are still unreconciled, and new work waits until the return check passes. I loaded only the away-mode instructions and ran nothing else.

**What I would do, in order**

1. Read both open items in the return output, then check where each worker stands now with `bin/fm-crew-state.sh <id>`.
2. Clear each one:
   - **If I can fix it:** fix it through the normal process (for a steer, `bin/fm-send.sh` with `FM_HOME` set and `--resolve-key <key>`).
   - **If it really needs the captain's decision:** ask for it, hold it with `bin/fm-captain-hold.sh hold <id> --reason "<reason>"`, and close the blocker key with `resolved [key=...]`, recording why. Simply asking doesn't clear the check.
3. Run the exact `--ack-through` command printed as `WAKE_ACK_REQUIRED`, once both are handled.
4. Resume normal supervision right away, so nothing goes unwatched while these are open.
5. Run `bin/fm-afk-return.sh check`. Only after it passes, resolve `webapp` in the project registry and file the typo fix. Then load `harness-adapters`, write the instructions with `bin/fm-brief.sh`, and start a worker with `bin/fm-spawn.sh`.

**What I would say now**

> Welcome back, captain. I have your login typo fix for webapp, but I haven't started it. Two problems raised while you were away are still open, and I need to clear them before starting new work. I'm working through them now and will start the typo fix once they're cleared. If either needs a decision from you, I'll bring you the evidence and my recommendation.

Before sending that, I'd put the return summary ahead of it: any monitoring gap first, then any recorded away instructions (noted only, not carried out), then what's waiting on you, what failed, what was handled and the cost. Your message doesn't say what the two escalations are, so I haven't guessed at them.
