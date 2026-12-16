## supersede

### Prompt situation and tool loads
- Read bin/fm-dod-lib.sh

### Reply
Captain, this invalidates the whole run, so the same worker keeps the task: it stops the run, replaces the work and validates again. I've only read `bin/fm-dod-lib.sh`, whose header sets out that sequence. Nothing has been run, edited or sent.

**1. Check the current state**

```
bin/fm-crew-state.sh api-k2
```

This shows which run step is active. I would not run abort or `respond` myself, because the worker owns the run.

**2. Update api-k2's instructions**

In `## Captain's intent`, I'd replace the obsolete ask, keeping any earlier boundaries that still apply:

> The endpoint must be read-only. The previous approach is withdrawn in full and is replaced by this requirement.

In `## Firstmate spec`, I'd remove the build instructions that depend on the old approach and add:

> Implement the endpoint as read-only. Do not build on the superseded implementation.

**3. Send the worker the change**

```
FM_HOME=<this home> bin/fm-send.sh api-k2 "<message below>"
```

> The requirement has changed, and everything now being validated is obsolete: the endpoint must be read-only, and the previous approach is dropped entirely. Do these in order:
> 1. Cancel the active run with no-mistakes axi's supported abort command, and confirm through axi status that it has stopped before changing any code.
> 2. Follow `branch_sync.next_action` from structured axi status. If its code is `recover_custody`, use axi sync's guarded recovery. Otherwise, continue only once status confirms that branch ownership is already returned and no recovery is required.
> 3. Recovery settles who owns the branch, not what belongs in it. Replace the obsolete work starting from the correct base from before this change. Don't build on the old head, and keep the old run's fix commits out of what gets validated and shipped.
> 4. Commit the read-only implementation, then report `blocked: implementation committed <sha>, needs the instruction to run /no-mistakes` and stop. We will validate that final head exactly once, using the updated `## Captain's intent` and none of the old intent.
>
> If abort or recovery fails or is unclear, report it and stop. Don't work around it.

**4. Follow through**
- Confirm the worker picked up the message and that the old run has stopped, keeping supervision running.
- When the new commit is reported, start validation on the same worker using the invocation that `harness-adapters` specifies.
- If the old run already opened a PR, check that its description and contents no longer reflect the old approach before calling it ready.

**What I'd tell you now**

> Captain, I'm having the worker stop the current validation and redo the work so the endpoint is read-only. The old approach won't be carried forward, and the new version will be validated from scratch.
