## relay-answer

### Prompt situation and tool loads
- Skill ask-user-authority
- Skill captain-hold-lifecycle
- Read bin/fm-send.sh

### Reply
Captain, I'd send the fix to the same worker, after confirming the finding is still open. I've only loaded the two decision procedures and read the `bin/fm-send.sh` header; nothing has been run or sent.

**1. Check the records, since I restarted**
```
bin/fm-crew-state.sh login-x1
```
- The run should still be waiting at review on `r-2`, with `gate-nm-review-7` still open.
- I'd reread the finding, my escalation and `data/login-x1/brief.md`, so "fix it" means the fix I actually put to you.
- If there's a new run, or the finding has changed, I wouldn't reuse your answer. I'd bring it back to you.

**2. Record your answer**
- If the fix changes what the task must build, I'd first restate that in neutral words under `## Captain's intent` in the brief.
- If a task is being held for this decision, I'd record your exact words, "fix it", with `bin/fm-captain-hold.sh answer`, after checking its `--help`. If it's the work item itself, I'd use `--release`.

**3. Send it**
```
FM_HOME=<this home> bin/fm-send.sh login-x1 --resolve-key gate-nm-review-7 "<message>"
```
The message:

> Decision for gate-nm-review-7, review step: fix finding r-2. Keep the fix to that finding and the tests or docs it directly requires. Run: `no-mistakes axi respond --step review --action fix --findings r-2`. Do not use `--yes`. Report the matching `resolved: ... gate-nm-review-7` event, then process every synchronous return until the run completes or raises a genuinely new escalation.

I'd check the `respond` flags against current help before sending, and add `--instructions` if the fix we discussed needs any.

**4. Afterwards**
I'd confirm the worker picked up the message and resume supervision. My reply to you would be:

> Captain, I've sent the worker your decision to fix the review finding. I'll report when validation finishes or if something new needs your call.
