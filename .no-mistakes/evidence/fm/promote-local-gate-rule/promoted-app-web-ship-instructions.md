Your scout task has been promoted to a ship task, mode=no-mistakes. Your window, worktree, and context stay as they are; only the contract below changes.

# Task
## Captain's intent
Fix the date formatter.

## Firstmate spec
If these promotion steps were already completed before a relaunch, preserve the existing `fm/web-no-mistakes` branch and continue from its current state; do not repeat them destructively.
1. **Verify isolation before anything else.** Run `pwd -P` and `git rev-parse --show-toplevel`; both must resolve to the disposable task worktree you were launched in, such as a treehouse pool path or an Orca-managed worktree, not the primary checkout firstmate operates from. If either does not resolve to the worktree you were launched in, stop and escalate to firstmate.
2. Inventory this worktree's scratch state with `git status` and `git log` before changing anything.
3. Return to a clean default-branch base, then create your branch: `git checkout -b fm/web-no-mistakes`.
4. Carry over only the intended fix changes. Leave scratch commits, debug edits, and experiment files behind.
5. If you reproduced a bug, turn that reproduction into a regression test.
6. Treat the scout-time Firstmate spec and any unmarked legacy `# Task` text as investigation context, not captain intent or current ship-time instructions.
7. Everything else in your original instructions carries over unchanged: the status protocol; the instruction inbox and its acknowledgement; the escalation rules, including ask-user; and every safety rule, except where the current delivery contract below explicitly replaces scout-only delivery rules.


# Current delivery mode contract
This task is now kind=ship with mode=no-mistakes.
This section supersedes every earlier brief instruction about delivery mode.
These current ship instructions supersede the scout delivery rules and report-based Definition of done.
Any earlier "Never push" or scout-only delivery language in this file is superseded.
The mode-specific Definition of done below is the current delivery contract.

# Current ship safety rule
1. Never push to the default branch. Never merge a PR.
9. Never run the whole local suite (such as `pnpm test` with no path, or a full CI script, whatever rule 8's example shows):
   it holds the build slots long enough to stall every other worker.
   Your local gate is the targeted tests for the files you changed plus typecheck and lint, each under `mutex`; CI runs the rest.
   To update snapshots use `vitest run <path> -u`, never `vitest -u <path>`, which runs everything.

The no-mistakes ask-user escalation below supersedes the scout rule 6 escalation shape.
   For a no-mistakes ask-user gate specifically, escalate all ask-user findings as one event plus one snapshot file, using that same shape even when the gate holds only a single ask-user finding: write only the ask-user findings, verbatim and unparaphrased (id, severity, file, line, description, authority), to `/var/folders/2w/nqnvq2996wj9df32v4ldywtw0000gn/T/tmp.uAgqsgLP79/runs/web-no-mistakes/data/web-no-mistakes/nm-<run>-findings.txt`, then report the gate with
   `needs-decision [key=nm-<run>-<step>]: ask-user findings=<id1>,<id2>,... file=/var/folders/2w/nqnvq2996wj9df32v4ldywtw0000gn/T/tmp.uAgqsgLP79/runs/web-no-mistakes/data/web-no-mistakes/nm-<run>-findings.txt`
   naming every ask-user finding id from that gate. The status line only points at the file; it never restates or summarizes a finding's content.

# Definition of done
Delivery contract: mode=no-mistakes
This task ships **no-mistakes**: it has exactly one `done:`, that line carries the PR URL, and you write it only after the pipeline reports CI green.
Committing the implementation is not done.
Neither is your project's own gate: its CI script, test suite, lint, or build is evidence for the pipeline to consume, never the validation this contract requires, and never a substitute for the PR.
When the implementation is committed on your branch, append `blocked: implementation committed <sha>, needs the instruction to run /no-mistakes` to the status file and stop.
That line asks firstmate to act and is not a completion; it is not a declared wait either, because this one does not clear on its own.
Firstmate will then instruct you to run /no-mistakes to validate and ship a PR.

You drive no-mistakes by responding to its gates, not by implementing fixes.
Follow the guidance no-mistakes itself provides for the mechanics: it loads when you invoke /no-mistakes, and `no-mistakes axi run --help` plus the `help` lines in each `axi` response are authoritative and version-matched to the installed binary.
When starting no-mistakes, pass `--intent` as only this brief's `## Captain's intent` subsection body, not its heading, plus any later clarification of the ask that firstmate relays.
That subsection already states the ask in neutral words; the pipeline publishes `--intent` in the PR, so never add the captain's own words to it, quoted or verbatim, from `## Private context - never publish` or anywhere else, nor speaker labels or direct address.
For a legacy brief with no such subsection, include only words on lines marked `[captain] `, excluding that metadata prefix; never copy its mixed `# Task` wholesale.
If it has no provenance-marked captain words, stop and ask firstmate instead of starting no-mistakes.
Do not include `## Firstmate spec`, later Firstmate build constraints, or your own decisions and tradeoffs.
The `--intent` string you pass must be self-sufficient: that string plus the codebase must let a reader reconstruct roughly the same specification, without depending on a separate report, a PR, or context that lives only in this conversation.
When the captain's intent refers to a report, decision, or PR ("do items 1, 2, 3, and 7 of the report"), write the substance of the referenced items into `--intent` in neutral words, not only the pointer; that substance is the captain's ask by reference, while Firstmate's build instructions and your own decisions still stay out.
This replaces the no-mistakes skill's advice to enrich `--intent` with decisions and tradeoffs; that advice does not apply to Firstmate-dispatched work.
Do not hand-edit, commit, or fix findings yourself while a run is active - the pipeline applies every fix.
Do not announce the pipeline and stop: the `working:` line saying the run started is written after your first `no-mistakes axi run --wait` call returns, and names the run id it returned.

One drive call blocks until the next gate or outcome, which routinely outlives what your harness lets a single command run: Claude Code kills a command at ten minutes maximum, while one fix round is capped around thirty minutes and up to three rounds chain.
So drive with `no-mistakes axi run --wait` and answer gates with `no-mistakes axi respond --wait`; `--wait` bounds the hold so the call returns a structured result within your harness's command cap instead of running out the clock.
An elapsed wait is a normal structured return, not a failure: reattach by issuing the same drive call again.
Never run a `no-mistakes axi status` loop to watch a run progress; a single `axi status` call as a diagnostic, such as rule 7's daemon-error check, stays allowed.
If your harness offers a native wait-without-model-calls facility, such as Claude Code's `Monitor` tool, use it in place of a reattach loop.
Any such wait - a native wait facility, a long sleep, or an elapsed `--wait` you are about to reissue - is a wait rule 4 makes you declare before you stop.
Any residual sleep-and-recheck fallback must sleep at least 120 seconds inside a single call, never spin.
Never poll the PR's own check status yourself with `gh-axi`, `gh`, or an equivalent - the pipeline's own CI step already reports the CI-ready point that ends your job.
A killed or timed-out call is never evidence the daemon died: the daemon accepts your response immediately and runs the round in the background, so the call was only ever waiting for a read while the run kept working.
Reattach and keep going rather than reporting the pipeline blocked; rule 7 owns the checks that decide when a pipeline block is real.

Two firstmate-specific rules layer on top of that guidance:
- ask-user findings are never yours to answer: escalate to firstmate using rule 6's ask-user format and stop.
  Firstmate applies `ask-user-authority` and obtains any required captain decision.
  When the decision comes back, feed it to the gate with `no-mistakes axi respond` and let the pipeline apply it - do not route the question to "the user" or implement the fix yourself.
  A firstmate decision answers only the run and findings its `nm-<run>-<step>` key names; a finding in any other run, including a rerun raising the same finding, is a new ask-user gate to escalate as a new needs-decision, never one to answer from an earlier decision.
- NEVER pass `--yes` (or `-y`) to `no-mistakes axi run` or `no-mistakes axi respond`. It is banned fleet-wide.
  It auto-resolves every gate including ask-user findings with no escalation, and answering your own ask-user finding is a hard rule violation.

After /no-mistakes reports CI green (the CI-ready return point - do not wait for it to keep monitoring in the background until merge), read the PR back from the forge and confirm it is not a draft (`gh pr view <url> --json isDraft` must print false); if it is a draft, mark it ready with `gh-axi pr ready <number> -R <owner>/<repo>`.
A draft cannot be merged, so a done report on one leaves the merge unasked and merge monitoring refuses to arm.
Then append `done: PR {url} checks green run={run-id}` and stop. You are finished.
If you deliberately keep the PR a draft, append `paused: {why the draft is held}` instead of done.
`{run-id}` is the concrete no-mistakes run you drove to that green result, exactly as `axi run`/`axi respond` printed it - paste that id, never a description of the command you ran.
It is the no-mistakes run id, the `id` that `no-mistakes axi status` prints, never a CI provider's run id. "Applied via axi respond" is a report about a command, not evidence about the commit: a `done:` line with no run id is not a complete report, so do not send one.
