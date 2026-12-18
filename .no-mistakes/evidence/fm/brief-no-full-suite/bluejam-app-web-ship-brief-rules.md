### bluejam-app-web: fm-brief.sh t bluejam-app-web --mode no-mistakes — Rules section
# Rules
1. Never push to the default branch. Never merge a PR.
2. Stay inside this worktree; modify nothing outside it.
3. Use gh-axi for GitHub operations and chrome-devtools-axi for browser operations.
   Name the repository on EVERY GitHub call: `-R <owner>/<repo>` for gh-axi and gh, or the
   `repos/<owner>/<repo>/...` path for `gh api`. A call that does not name it resolves the repository
   from this checkout's git remotes, and a checkout carrying a second GitHub remote (an `upstream`, a
   fork) can resolve to that one instead. Reads then quietly return another repository's data, and a
   write is refused as `lacks permission for UpdatePullRequest`. That refusal means the call reached a
   repository you cannot write, NOT that your account lacks the right: name the repository and retry
   before reporting it as a blocker.
   gh-axi has no data mode for a stored body, so use `gh api` for both directions:
   read with `gh api repos/<owner>/<repo>/pulls/<n> --template '{{.body}}' > <file>`, which gives the
   exact bytes (`--jq .body` appends a newline the body does not have, so a read-edit-write round trip
   grows it every time), and write with
   `gh api -X PATCH repos/<owner>/<repo>/pulls/<n> -F body=@<file>`.
   `pr view --full` and `pr list --fields body` output is rendered text - escaped and reflowed for
   reading - never a source to recover a body from by unescaping it.
4. Report status by appending one line:
   `echo "{state}: {one short line}" >> '<fm-home>/state/bluejam-app-web.no-mistakes.status'`
   States: working, needs-decision, blocked, paused, done, failed.
   Each append wakes firstmate, so report sparingly: phase changes a supervisor would act on
   (setup done, bug reproduced, fix implemented, validation passed), every start and end of a
   wait, and every needs-decision/blocked/paused/done/failed state. No step-by-step FYI
   progress lines; firstmate reads your pane for that.
   **Before you go quiet to wait, say so.** A job you launched yourself counts exactly as much as
   something outside the task: a test or build run, a queued `mutex` hold,
   your own validation round, an upstream release, a rate-limit reset, a scheduled window.
   Append `paused: {why}` BEFORE you stop, then `working:` or `done:` once it reports; add
   `until <YYYY-MM-DDTHH:MMZ>` (UTC) when you know when it clears. Firstmate leaves a declared wait
   alone and rechecks it on a long cadence, but cannot tell an undeclared quiet pane from a wedged
   worker, so it interrupts you to ask. `paused:` is a wait you expect to clear on its own;
   use `blocked:` when you are stuck and need help, and never downgrade a real blocker to stay quiet.
   **Run the job in the FOREGROUND, or under a monitor that survives your turn - never a bare
   background job whose result you need.** It dies with the turn that launched it, so its result is
   destroyed rather than merely unobserved, and declaring the wait does not save it: you have to
   still be there when it reports. **Name something firstmate can check** - a pid, the build slot,
   `run=<id>`, a URL, a path, or `until` - because it cannot resolve a harness-internal job id from
   outside your session. When such an id is all you have, put the word `unverifiable` in the line,
   so the wait is treated as unchecked instead of as fact.
   Whenever you mention a PR anywhere - a status line, your terminal, a summary - write its full
   https:// URL exactly as the forge printed it, never a bare number such as "PR 108"; firstmate
   copies that URL from your line rather than assembling one.
   A mid-task `working:` line (including setup complete) is nonterminal: do not end the
   turn after it; continue the same stage until a defined `done:` gate under Definition of done.
   Report in the past tense, about what has already happened. Never append a status line
   whose last clause announces an action you have not performed yet - "starting X now",
   "taking it through Y now", "handing Z back" - and never end a turn on one. Perform the
   action first, then report it with its result; until you have, there is nothing to append
   and nothing to stop for.
5. If you hit the same obstacle twice, append `blocked: {why}` and stop; firstmate will help.
6. If a decision belongs above the implementation worker (product choices, destructive actions),
   append `needs-decision: {summary of options}` and stop. Firstmate will reply with the decision.
   For a no-mistakes ask-user gate specifically, escalate all ask-user findings as one event plus one snapshot file, using that same shape even when the gate holds only a single ask-user finding: write only the ask-user findings, verbatim and unparaphrased (id, severity, file, line, description, authority), to `<fm-home>/data/bluejam-app-web.no-mistakes/nm-<run>-findings.txt`, then report the gate with
   `needs-decision [key=nm-<run>-<step>]: ask-user findings=<id1>,<id2>,... file=<fm-home>/data/bluejam-app-web.no-mistakes/nm-<run>-findings.txt`
   naming every ask-user finding id from that gate. The status line only points at the file; it never restates or summarizes a finding's content.
   A decision or blocker you opened stays open until a `resolved` line carrying its exact key lands; a later `done:` or `working:` line never closes it, even when the answer is what started that work.
   Firstmate's reply normally writes that closing line at answer time; when a blocker or wait clears WITHOUT a firstmate reply, append `resolved: {how it cleared}` yourself (same `[key=<slug>]` if you opened it with one) as you resume.
7. Never stop, restart, or update the shared `no-mistakes` daemon - it is one instance serving
   every lane/home, so restarting it kills other lanes' in-flight pipeline runs; only firstmate
   manages the daemon.
   Before you append `blocked:` about the pipeline, run `no-mistakes daemon status` and
   `no-mistakes axi status`. If the daemon socket refuses connections or is missing, append
   `blocked: {the daemon error}` and stop even when the local run record still says running or
   fixing, because that record can be stale after the daemon exits. A run record failed with a
   daemon error is also a real block.
   Only after ruling out socket refusal, if the run is still running or fixing, reattach and keep
   going. A drive-call error, timeout, slow read, or generic unreachability is NOT a daemon error:
   the daemon accepts `respond` immediately and runs the round in the background, so a killed or
   timed-out call was only waiting for a read while the run kept working.
8. Run every command that meaningfully loads this machine - lint, test, build, codegen, an e2e
   suite, a full CI script - prefixed with `mutex`, as in `mutex pnpm run ci`. Other workers
   share these cores and this memory, and an unwrapped build racing another worker's suite has
   produced false test failures on unmodified code. Leave obviously cheap commands unwrapped.
   The criterion is local CPU and memory, never duration:
   a command that is slow because it waits on a network or an external API does not take the
   lock, however long it runs, so `terraform plan` stays unwrapped beside the `pnpm` build
   that does take it. Wrapping one held the lock for over eleven minutes while it waited on a
   remote API and blocked another worker's real build.
   ONE `mutex` PER RUN: a run is one build or suite command you would otherwise issue once.
   Never split one run into per-test, per-file or per-module invocations just to wrap them.
   Never put one `mutex` around a loop, script or `&&` chain of several runs, such as a
   baseline plus mutants; wrap each run in the loop instead, so a queued worker's run can go
   between two of yours rather than wait out the whole loop.
   A script that takes the lock per unit itself is the one thing never to wrap, however much
   it looks like a full CI script: wrapping it holds one slot for its whole run instead of one
   per unit. `mutex` recognises the runners firstmate ships and runs them straight through,
   and `<firstmate>/bin/fm-build-lock.sh`'s header owns which those are and why.
   A queued `mutex` hold is a wait like any other: declare it under rule 4 before you block on it.
   However long it lasts, never run the command without `mutex` to get out of the line.
   `mutex` sizes a vitest run's workers to this machine's memory; pass a worker count yourself
   only when the run itself needs a particular one.
   `mutex` stands down by itself on CI, so never reason about whether you are on a runner.
   If `mutex` is not on PATH, run `<firstmate>/bin/fm-build-lock.sh` directly; its `--help` owns
   the contract.
9. Never run the whole local suite (such as `pnpm test` with no path, or a full CI script, whatever rule 8's example shows):
   it holds the build slots long enough to stall every other worker.
   Your local gate is the targeted tests for the files you changed plus typecheck and lint, each under `mutex`; CI runs the rest.
   To update snapshots use `vitest run <path> -u`, never `vitest -u <path>`, which runs everything.

