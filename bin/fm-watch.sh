#!/usr/bin/env bash
# Firstmate watcher.
# Classifies supervision wakes in bash. In normal mode it absorbs benign wakes
# and keeps blocking; it queues and exits only for actionable wakes.
# The no-verb signal and stale path is absorb-only-on-positive-evidence: a wake
# is absorbed only when the crew shows it is still working through an actively
# running no-mistakes step or a backend busy signal. A home that opts in with
# config/turnend-churn-absorb lets a bare turn-end also use bounded pane churn
# since the previous poll. Every other no-verb wake surfaces, so a crew
# that finishes (or stops and waits) is never silently swallowed. A declared wait,
# either a paused: external wait or a verified captain-held transfer, is the
# separate idle absorb case and re-surfaces only on its long bounded cadence,
# although its initial no-verb status signal still surfaces in normal mode.
# A bare turn-end while a paused: line is the worker's latest declaration is
# absorbed the same way, and surfaces only when that wait is due its recheck.
# That cadence is hours long and condition-aware: a paused: line naming
# `until <UTC ISO 8601>` is rechecked when that time passes, but a declared time
# beyond FM_PAUSE_RESURFACE_SECS cannot extend the ordinary recheck cadence, and
# while the away-posture record (state/.afk-contract) exists an
# item held for the captain is never rechecked at all, in either posture.
# While state/.afk exists, the daemon owns triage and this watcher queues and exits
# on every wake. Printed reason lines:
#   signal: <file>...      status/turn-end signals, surfaced when a listed status
#                          span has a captain-relevant event OR a no-verb signal lacks
#                          positive execution evidence, unless afk is active
#   stale: <window>        a provably-working stale is ALWAYS absorbed (with a wedge
#                          timer) regardless of what the status log says - an active
#                          run-step or busy pane outranks even a captain-relevant log
#                          line, since the crew's own log gets no new entry once
#                          firstmate hands it to a no-mistakes validation. A declared
#                          external-wait pause or verified captain-held transfer is
#                          absorbed instead with its own long re-surface cadence,
#                          never as a wedge, and that recheck reason names which
#                          human the wait is on. Only when neither absorb class
#                          applies does the log's last line decide:
#                          terminal (captain-relevant) or non-terminal (no verb),
#                          both surfaced at once. A provably-working stale past the
#                          wedge threshold also surfaces, with an "escalation N"
#                          count in the reason; at FM_WEDGE_DEMAND_INSPECT_COUNT
#                          consecutive escalations on the SAME pane, the reason
#                          also carries a "demand-deep-inspection" marker so the
#                          wake payload itself, not just repetition, forces a
#                          closer look instead of another routine supervision
#                          resume. Unless afk is active. A pane whose own task
#                          worktree was written during the quiet window is
#                          deferred rather than escalated (wedge_defer_writing),
#                          because files appearing there are liveness the pane and
#                          the run step cannot show; that deferral still
#                          re-surfaces once per PAUSE_RESURFACE_SECS, and a pane
#                          that writes nothing keeps the unchanged schedule.
#                          A crew whose own attributed validation run is still
#                          working with recent activity restarts the timer
#                          instead of escalating (crew_run_activity_is_recent),
#                          but only while a live `no-mistakes axi run|respond`
#                          sits in the pane's process tree
#                          (fm_backend_pane_blocked_on_axi): a worker blocked on
#                          that run is working, one at a prompt is not. A quiet,
#                          parked, finished or absent run, or no such process,
#                          escalates.
#                          A genuinely busy pane
#                          (window_is_busy true) is exempt from the above, but
#                          only up to BUSY_TURN_MAX_SECS with no completed turn
#                          (state/<id>.turn-ended, or the spawn record before any
#                          turn completes). Past that bound, a declared external
#                          wait or verified captain-held transfer uses the long
#                          pause recheck cadence; under daemon-backed afk an
#                          external wait is instead handed to the daemon as this
#                          plain reason once per declaration, while captain-held
#                          work stays silent until return
#                          (busy_turn_bound_check owns that split);
#                          every other pane goes through the same wedge timer and
#                          surfaces with the identical "stale: ..." reason,
#                          escalation count, and demand-deep-inspection marker,
#                          for human inspection only - never an automatic
#                          interrupt, signal, or restart of the worker or its
#                          tool process. A task that
#                          bin/fm-awaiting-landing-lib.sh reports awaiting
#                          landing never reaches any of this triage, in either
#                          posture: no stale wake, no wedge timer, and no
#                          escalation count. A task whose agent firstmate stopped
#                          on purpose (state/<id>.agent-stopped) with work not
#                          landed surfaces ONCE per stop record as "agent stopped
#                          deliberately ... not a wedge" and then only absorbs
#                          (stopped_agent_hold); a declared wait and any class
#                          the awaiting-landing owner names keep their own path.
#                          A pane whose agent is gone (fm_backend_agent_state reads
#                          `dead` or `missing`) about to wedge-escalate surfaces
#                          ONCE per agent as "agent gone ... not a wedge" and then
#                          only absorbs (wedge_dead_agent_hold); an alive or
#                          unreadable agent keeps the ordinary ladder.
#   stale: <window> (paused ...s, agent gone (dead|missing) - its declared wait
#                    cannot clear ...)
#                          a worker's own paused: wait whose agent has exited,
#                          surfaced ONCE per agent at first sight rather than at
#                          the long recheck, then held to that cadence; a
#                          captain-held transfer, a secondmate, and an agent
#                          firstmate stopped on purpose stay on the cadence
#                          (paused_agent_gone_surface)
#   stale: <window> (the worker's turn ended ...s ago while a run of its own is
#                    still going - pid N, held Ns, running: ...)
#                          the pairing a held build slot alone cannot show: the
#                          work IS progressing and no agent is attached to it.
#                          The wedge ladder is HELD for as long as that run is
#                          live - never escalated toward a relaunch that would
#                          kill it, never suppressed either - and this reason
#                          re-surfaces only on the long pause cadence, naming the
#                          holder's pid, command and elapsed time so a long run
#                          can be told from a stuck one
#   stale: <window> (the worker's own run has finished and its turn was already
#                    over, so nothing collected the result - was ...)
#                          the held run above is gone while the turn is still
#                          over, so a finished result is sitting there
#                          unobserved. Surfaced AT ONCE rather than on any
#                          cadence, because the whole cost of this condition is
#                          the time that result spends uncollected; the fix is to
#                          steer the worker to read it, never to relaunch
#   stale: <window> (paused ...s, awaiting external - ... . This wait names
#                    nothing this supervisor can check, ...)
#                          an ANNOTATION on the declared-wait recheck, not a wake
#                          of its own: the wait named no pid, build-slot holder,
#                          run id, URL, path or clearing time, so nothing
#                          firstmate can run confirms the work still exists. The
#                          bounded cadence is deliberately unchanged - only the
#                          reason says so. A captain-held transfer is never
#                          annotated, its subject being the captain rather than a
#                          job (status_wait_subject_class in
#                          bin/fm-classify-lib.sh owns the classification, and
#                          bin/fm-brief.sh's PAUSE_RULE owns the worker's side)
#   stale: <window> (paused ...s, awaiting external - declared pause, ...; first
#                    seen quiet with its agent not confirmed stopped, ...)
#                          the first sight of a declared wait whose agent is live
#                          or unreadable. It still surfaces once, at once - a
#                          live agent can be held at a prompt behind its own
#                          declaration - but worded as the declared wait it is,
#                          never bare; later sights of the same declaration take
#                          the long cadence (declared_wait_wording owns the
#                          wording, pause_state_class the liveness split)
#   stale: <window> (unread firstmate instruction: ...)
#                          the steering-inbox ladder spent its delivery-attempt
#                          budget on an idle pane without an acknowledgement
#   stale: <window> (worker cannot receive messages: ...)
#                          every attempt of that budget found the live, idle
#                          worker's composer holding unsent text. Two shapes
#                          share this lead because both stop a worker being
#                          reachable, and the reason names which: text
#                          firstmate never typed, which is reported and never
#                          typed behind or cleared because it is someone
#                          else's, or firstmate's own doorbell that went in
#                          and never came out, which no available mechanism
#                          clears and whose recovery is a relaunch
#                          (bin/fm-task-inbox-lib.sh owns the state model and
#                          the evidence for that boundary)
#   stale: <window> (worker unreachable: ...)
#                          the pane has been continuously busy past the
#                          steering-inbox busy bound while an instruction
#                          stayed unhandled, so no doorbell could ever be
#                          typed into it - the signature of a worker held on
#                          a blocking harness prompt rather than one merely
#                          working slowly
#   stale: <window> (steering-inbox ladder bookkeeping unwritable: ...)
#                          an unhandled record's ladder cannot advance; quiet
#                          successful attempts never wake firstmate
#                          (bin/fm-task-inbox-lib.sh owns the ladder policy)
#   check: <script>: <out> authenticated check output, always actionable; a PR
#                          merge poll prints `merged`, or
#                          `merge-queue-removed <url> at=<time> reason=<reason>`
#                          once per merge-queue removal of a pull request this
#                          home asked to merge (bin/fm-pr-queue-poll.sh)
#   check: process-event result captured: <keys>
#                          a durably captured process-to-event result is queued
#                          and has not been surfaced yet; reported once per
#                          captured generation, never again while that record
#                          stays queued and never once it is acknowledged
#   check: process-event source stranded: <keys>
#                          a registered process-to-event source has a claim
#                          reconcile will not displace and nothing collecting
#                          for it (bin/fm-procevent.sh reconcile queues it
#                          once per stranded claim generation); the queued
#                          payload names what clears it
#   check: process-event source failed to start: <keys>
#                          a registered process-to-event source was launched by
#                          reconcile and did not prove it took the claim within
#                          the confirm window, so nothing is confirmed to be
#                          collecting for it and every cycle will relaunch it
#                          (bin/fm-procevent.sh reconcile queues it once per
#                          failure episode, and a later cycle that finds the
#                          source owned closes that episode); the queued
#                          payload names what to check. These three kinds are
#                          joined with `;` when more than one surfaces in a cycle
#   check: rejected unauthenticated state checks: <paths>
#                          unsafe state checks were refused without execution
#   check: rejected unauthenticated PR poll retirement receipts: <paths>
#                          invalid pending retirements were preserved without
#                          running a check or removing poll artifacts
#   heartbeat              fleet-scan backstop found an unsurfaced captain-relevant
#                          status, unless afk is active
#   check: inactive-outcome bounded poll-loop reconciliation found a suspicious
#                          inactive terminal outcome that still lacks its durable
#                          upstream receipt
#   check: secondmate wake-loop stalled: mate=<id> row=<seq> idle=<seconds>s
#                          an actionable row in an endpoint-recorded local
#                          secondmate home's durable wake queue did not advance
#                          between observations for FM_SECONDMATE_WAKE_STALL_SECS
#                          while the mate was not in an active turn (a busy mate
#                          is exempt only until the queue has been frozen for
#                          BUSY_TURN_MAX_SECS); declared external-wait pause
#                          rows do not feed this escalation, observation is
#                          read-only, and one parent notification covers each
#                          no-progress episode
#   check: fleet idle with ready work: in-progress=<n> capacity=<n> ready=<n> idle=<seconds>s
#                          this home has a free task slot and dispatchable queued
#                          work, and has had both continuously for
#                          FM_IDLE_FLEET_SECS. Detection only - nothing is
#                          dispatched, and what to start stays firstmate's
#                          judgement. Deliberately a `check` rather than a
#                          heartbeat, so the away-mode daemon escalates it
#                          instead of self-handling it; bin/fm-idle-fleet-lib.sh
#                          owns the condition and why it lives here
#   check: fleet idle detector disabled: <why>
#                          config/fleet-capacity exists but is not one positive
#                          integer, so the detector refused to evaluate rather
#                          than default around a typo
# For normal supervision, resume the session-start primary-harness protocol
# after each printed reason. Direct duplicate invocations of this script still
# no-op through the watcher singleton lock.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
mkdir -p "$STATE"

# Every library below is a canonical lint root in its own right, analysed by
# bin/fm-lint.sh with its full source graph, so each `source=/dev/null` here is
# an analysis boundary that adds no uncovered file. Following them from this
# large runtime is what made this file the costliest lint root: ShellCheck
# inlines a fresh copy of every followed source and its dataflow analysis grows
# with the inlined total, which reached about 46k lines and 8 GB of heap here.
# The trade is that this file's own dataflow does not see the libraries'
# definitions, so a variable or exit status flowing through a library call is
# checked only inside that library's root.
# The native event fast-path and only its true dependencies have one narrow
# production owner. The Herdr event-wait smoke test consumes this same owner
# without sourcing the entire watcher graph.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-push-transition-lib.sh"
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-pr-lib.sh"
# Only for the arm-time check on FM_PROCEVENT_LAUNCH_CONFIRM_SECONDS below;
# the per-cycle reconcile itself runs as a separate process.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-procevent-lib.sh"
# Single owner of durable merge-outcome publication, shared with
# bin/fm-pr-merge.sh so self and poll origins use the same role-routed outcome.
# The watcher still owns immediate delivery of its actionable poll result and
# poll retirement.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-merge-outcome-lib.sh"
# The durable merge-authority owner is shared with bin/fm-pr-merge.sh. The
# watcher consumes only its identity-bound record after a poll observes landing.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-merge-authority-lib.sh"
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-x-lib.sh"
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-check-lib.sh"
# Parent-owned secondmate missed-report guards: durable pending-reply
# expectations created by fm-send on marked secondmate requests. The tick is
# cheap when no records exist and never scrapes secondmate conversation.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-pending-reply-lib.sh"
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-busy-lib.sh"
# Steering-inbox loss detection: bin/fm-task-inbox-lib.sh owns the record,
# doorbell, re-ring ladder, and unavailable-endpoint contracts; this watcher
# supplies their live endpoint and busy checks plus wake emission
# (inbox_steer_check below).
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-task-inbox-lib.sh"
# The away-posture record (state/.afk-contract) is the posture in both the
# attended and the afk session; bin/fm-afk-contract.sh owns its schema and this
# watcher reads only its presence (afk_record_present below).
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-afk-contract.sh"
# Idle-fleet detection: bin/fm-idle-fleet-lib.sh owns the condition itself, the
# three numbers it compares, and why the detector lives in this watcher rather
# than in the away-mode daemon. This watcher supplies only the cadence, the
# sustain window, and the wake (idle_fleet_tick below).
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-idle-fleet-lib.sh"
# Awaiting landing: bin/fm-awaiting-landing-lib.sh is the one owner of "finished,
# held by firstmate, nothing says it cannot land", and the pane-staleness loop
# below asks it rather than inferring that state from the status verb or the
# deliberate-stop record.
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-awaiting-landing-lib.sh"
# Unrecorded-PR detection: bin/fm-unrecorded-pr-lib.sh owns the condition (an
# open PR on a task's branch while its record carries no pr=) and its one forge
# query per sweep; this watcher supplies the cadence, re-surface window, and
# wake (unrecorded_pr_tick below).
# shellcheck source=/dev/null
. "$SCRIPT_DIR/fm-unrecorded-pr-lib.sh"

WATCH_LOCK="$STATE/.watch.lock"
WATCH_PATH="$SCRIPT_DIR/fm-watch.sh"
WATCHER_DOWNTIME_MARKER="$STATE/.watcher-down"
# The singleton-lock acquisition, EXIT trap, and the blocking supervision loop
# all live below the source guard at the very bottom of this file (see "Main
# entry"). Sourcing this file for unit tests therefore loads the functions -
# including the event-wait splice below - and returns before acquiring the lock
# or starting the loop. Running it as a script executes the runtime exactly as
# before, byte-for-byte.

# Portable stat. macOS (BSD) stat uses `-f <fmt>`; Linux (GNU) stat uses `-c <fmt>`.
# Do NOT use the `stat -f <fmt> ... || stat -c <fmt> ...` fallback form: on Linux
# `stat -f` is *filesystem* stat and writes a partial filesystem dump ("File: ...",
# "Blocks: ...") to stdout before failing, so the fallback's correct output gets
# appended to that garbage. Arithmetic under `set -u` then aborts on the stray
# token (e.g. the word "File" read as an unset variable), which silently kills the
# watcher mid-cycle. Detect the platform once and pick the right form.
# On Darwin, call /usr/bin/stat rather than PATH-resolved stat so GNU coreutils
# cannot shadow the BSD `-f` syntax.
if [ "$(uname)" = Darwin ]; then
  stat_mtime() { /usr/bin/stat -f %m "$1" 2>/dev/null; }        # epoch seconds of mtime
else
  stat_mtime() { stat -c %Y "$1" 2>/dev/null; }
fi
# bin/fm-classify-lib.sh owns status reported-state signatures and presentation
# markers, while bin/fm-wake-lib.sh owns their wake-facing routing, the legacy
# turn-ended signature, annotation staleness checks, and guarded bookkeeping writes.

POLL=${FM_POLL:-15}                   # seconds between cycles
# The liveness beacon is touched once per cycle, immediately before the
# terminal wait below (event_wait_or_sleep) as well as at the top of the next
# one, so a healthy cycle's beacon can legitimately age up to POLL seconds
# between touches. fm_poll_derived_grace (bin/fm-wake-lib.sh, already sourced
# transitively above) is the single owner of the max(300, poll+60)
# derivation - see docs/turnend-guard.md "Guard grace and the poll cadence".
# This recomputes the library default above now that the real configured
# POLL is known.
WATCHER_STALE_GRACE=${FM_WATCHER_STALE_GRACE:-${FM_GUARD_GRACE:-$(fm_poll_derived_grace "$POLL")}}
HEARTBEAT=${FM_HEARTBEAT:-600}        # base seconds between heartbeat scans
HEARTBEAT_MAX=${FM_HEARTBEAT_MAX:-7200}  # heartbeat backoff cap
CHECK_INTERVAL=${FM_CHECK_INTERVAL:-300}  # seconds between *.check.sh sweeps
CHECK_TIMEOUT=${FM_CHECK_TIMEOUT:-30}     # seconds allowed per *.check.sh
# The exit path publishes the downtime marker before it releases the singleton
# lock, and waits at most this long for the marker's lock, so a live process
# wedged on that lock cannot keep an exiting watcher alive, stale, and holding
# the singleton. Past the bound it exits still holding the lock as dead-pid
# evidence, and the successor's reclaim publishes the marker instead.
EXIT_LOCK_TIMEOUT=${FM_WATCHER_EXIT_LOCK_TIMEOUT:-5}
case "$EXIT_LOCK_TIMEOUT" in
  ''|*[!0-9]*|0) EXIT_LOCK_TIMEOUT=5 ;;
esac
HOME_SUMMARY_INTERVAL=${FM_HOME_SUMMARY_INTERVAL:-300}
case "$HOME_SUMMARY_INTERVAL" in
  ''|*[!0-9]*|0) HOME_SUMMARY_INTERVAL=300 ;;
esac
SIGNAL_GRACE=${FM_SIGNAL_GRACE:-30}   # seconds to linger after a signal so trailing
                                      # signals (a status write, then the same turn's
                                      # turn-end hook) coalesce into one wake
TURNEND_CHURN_ABSORB_SECS=${FM_TURNEND_CHURN_ABSORB_SECS:-900}  # longest a task's
                                      # bare turn-ends may be deferred on pane-churn
                                      # evidence alone (signal_turnend_panes_churned)
# Busy state is decided by the semantic contract in bin/fm-busy-lib.sh, which
# is the single owner of per-harness sources, source attribution, and the one
# remaining rendered-text fallback (Grok only).
# Always-on wake triage: most wakes during a long crew validation are benign (a
# working: note or turn-end while a pipeline runs, a no-change heartbeat). Rather
# than wake firstmate's LLM for each, this watcher classifies every wake in bash
# and ABSORBS the benign majority - it advances the suppression marker, logs to a
# debug log, and keeps blocking WITHOUT enqueuing or exiting. The no-verb signal
# / stale path is absorb-only-on-positive-evidence. The shared proof is an actively
# running no-mistakes step or a busy pane via crew_is_provably_working over
# fm-crew-state.sh; where config/turnend-churn-absorb opts in, a bare turn-end alone
# may also use bounded pane churn since the previous poll.
# Every other crew that stopped its turn is SURFACED, so a finish reported
# only through interactive pane menus (no done: status) is never swallowed. An
# ACTIONABLE wake (a captain-relevant signal, a no-verb signal without either
# eligible proof, any check, a stale pane whose crew is not provably working, a
# provably-working stale past the threshold, or anything unknown) is written to
# the durable queue and exits. That wakes the LLM through the background-task
# completion. The same classifier
# (fm-classify-lib.sh) backs the away-mode daemon; while state/.afk exists the
# daemon owns triage, so this watcher reverts to one-shot (enqueue + exit on every
# wake) and never double-triages - and never runs the costly provably-working read.
STALE_ESCALATE_SECS=${FM_STALE_ESCALATE_SECS:-240}  # idle secs before a provably-working stale escalates as a possible wedge
# A busy pane is unconditional proof of liveness with no built-in duration bound,
# so a hung foreground call can remain hidden even while its rendered busy
# footer changes every poll. BUSY_TURN_MAX_SECS bounds how long any busy pane
# may go without a completed turn or explicit native-harness progress (the
# marker-selection contract is in busy_turn_over_age below). Once this bound
# is crossed, busy_turn_over_age routes the pane through
# busy_turn_bound_check, which hands a crossed bound to the same
# STALE_ESCALATE_SECS-paced wedge_timer_check used for a provably-working
# non-busy stale - so it escalates via the existing stale reason, escalation
# counter, and demand-deep-inspection marker for human inspection only, never an
# automatic interrupt, signal, or restart - unless the crew declared the wait
# itself, which takes the long pause cadence instead. Set generously above
# any legitimate interval without observable progress, including silent long
# tool calls, builds, or test runs. It answers only "has this pane gone too
# long with no completed turn"; how long an unhandled steering-inbox
# instruction may ride a busy pane is a different question with its own bound
# in bin/fm-task-inbox-lib.sh, and neither is a substitute for the other.
BUSY_TURN_MAX_SECS=${FM_BUSY_TURN_MAX_SECS:-3600}
# A local secondmate's foreign queue is checked on every poll, but only after this
# bounded interval with no drain progress can it produce a parent notification.
# A healthy mate drains its queue between turns, not inside one, so this default
# sits above a real turn; it is only the backstop behind the active-turn gate in
# secondmate_wake_stall_tick, never a substitute for it.
SECONDMATE_WAKE_STALL_SECS=${FM_SECONDMATE_WAKE_STALL_SECS:-}
case "$SECONDMATE_WAKE_STALL_SECS" in ''|*[!0-9]*|0) SECONDMATE_WAKE_STALL_SECS=180 ;; esac
# Idle-fleet detection cadence and windows (idle_fleet_tick below).
# SCAN bounds how often the condition is evaluated at all: the cheap half reads
# only this home's own records, but the ready count costs a backlog subprocess,
# so it must not ride the 15s poll. It matches the away-mode daemon's own
# catch-all scan cadence, which is the same kind of periodic fleet read.
IDLE_FLEET_SCAN_SECS=${FM_IDLE_FLEET_SCAN_SECS:-}
case "$IDLE_FLEET_SCAN_SECS" in ''|*[!0-9]*|0) IDLE_FLEET_SCAN_SECS=300 ;; esac
# SECS is how long the condition must hold CONTINUOUSLY before the first alarm.
# A slot genuinely goes free for a few minutes between one task landing and the
# next dispatch, and that gap is normal operation, not a stopped fleet.
IDLE_FLEET_SECS=${FM_IDLE_FLEET_SECS:-}
case "$IDLE_FLEET_SECS" in ''|*[!0-9]*|0) IDLE_FLEET_SECS=900 ;; esac
# RESURFACE re-raises a condition that is still holding. One alarm per episode
# would be enough only if every alarm were acted on; the incident this detector
# exists for was eight hours of silence, so a single missed or deferred alarm
# must not buy another one.
IDLE_FLEET_RESURFACE_SECS=${FM_IDLE_FLEET_RESURFACE_SECS:-}
case "$IDLE_FLEET_RESURFACE_SECS" in ''|*[!0-9]*|0) IDLE_FLEET_RESURFACE_SECS=3600 ;; esac
# Unrecorded-PR detection cadence (unrecorded_pr_tick below). SCAN bounds how
# often the condition is evaluated; a sweep with a candidate costs one forge
# query, so it must not ride the poll cadence. RESURFACE is how often a finding
# firstmate handled without recording the PR is raised again while it holds.
UNRECORDED_PR_SCAN_SECS=${FM_UNRECORDED_PR_SCAN_SECS:-}
case "$UNRECORDED_PR_SCAN_SECS" in ''|*[!0-9]*|0) UNRECORDED_PR_SCAN_SECS=300 ;; esac
UNRECORDED_PR_RESURFACE_SECS=${FM_UNRECORDED_PR_RESURFACE_SECS:-}
case "$UNRECORDED_PR_RESURFACE_SECS" in ''|*[!0-9]*|0) UNRECORDED_PR_RESURFACE_SECS=3600 ;; esac
# A crew that declared a pause is idling on a known external wait, so its stale
# pane is absorbed rather than wedge-escalated.
# A captain-held or paused crew whose agent has confidently exited uses the same
# bounded cadence, while a live or ambiguously read agent surfaces on first sight
# and is then held to that same cadence; a secondmate earns the cadence on its
# declaration alone, because its endpoint liveness is deliberately never read
# (pause_state_class owns that split). A worker's own paused: wait whose agent
# exited first surfaces once as a gone agent (paused_agent_gone_surface owns
# which exits are expected and stay quiet).
# These cases re-surface once for a recheck every PAUSE_RESURFACE_SECS - far
# longer than the wedge threshold, but finite so a forgotten wait cannot rot
# invisibly - except an item held for the captain while the away-posture record
# exists, which is never rechecked (afk_record_present below).
PAUSE_RESURFACE_SECS=${FM_PAUSE_RESURFACE_SECS:-$FM_PAUSE_RESURFACE_SECS_DEFAULT}
# A declared wait that names WHEN it clears (`paused: ... until <UTC ISO 8601>`,
# status_paused_until in fm-classify-lib.sh) is condition-aware: it is not
# rechecked before that time, and it is rechecked once as soon as that time
# passes even when the flat cadence has not elapsed, then held to the cadence.
# Consecutive event-path failures (fm_backend_wait_transition returning 2 -
# connect/subscribe failure) before the push fast-path is disabled for the rest
# of this watcher process and the loop reverts to pure polling (report section
# 5c trigger 3: proven-unreliable-at-runtime). A watcher restart re-probes
# capability, so a transient herdr hiccup self-heals on the next cycle chain.
EVENT_CAP_FAIL_MAX=${FM_EVENT_CAP_FAIL_MAX:-3}
# Per-process memo for the push-capability probe (fm_backend_events_capable runs
# a ~220KB `herdr api schema` read, too heavy to repeat every poll). Keyed by
# "<backend>:<session>"; re-probed only when that key changes.
_event_cap_key=""
_event_cap_ok=0
_event_cap_fails=0

# afk_present: 0 while the away-mode flag exists. When set, the daemon wraps this
# watcher and owns triage, so the watcher must behave one-shot (enqueue + exit on
# every wake) and let the daemon classify - never absorb here, or the daemon's
# digest/injection layer would never see the wake.
afk_present() { [ -e "$STATE/.afk" ]; }

# afk_record_present: 0 while the away-posture record exists (the captain is
# away, in either supervision shape). While it exists an item held for the
# captain is never rechecked: there is nobody to answer it, the return brief
# lists it, and a recheck would only churn (the 2026-09-07 away-window audit
# counted hourly rechecks of captain-held items as pure noise). Declared
# external waits keep their condition-aware cadence in both postures.
afk_record_present() { fm_afk_contract_present "$STATE"; }

# captain_held_silenced <status-line>: 0 when the line declares a captain-held
# transfer and the away-posture record exists, so every stale path absorbs the
# pane silently instead of rechecking it.
captain_held_silenced() {  # <status-line>
  status_is_captain_held "$1" && afk_record_present
}

hash_pane() {
  if command -v md5 >/dev/null 2>&1; then md5 -q; else md5sum | cut -d' ' -f1; fi
}

# window_busy_state: the task's SEMANTIC busy verdict - busy, idle, unknown, or
# dead - through the busy-state contract (bin/fm-busy-lib.sh), with the
# producing source dropped. <tail40> is the same bounded capture already read
# for hashing and is consumed only by the Grok-scoped fallback inside the
# contract.
# Most callers only ask "is it busy" and use window_is_busy below. A caller
# that must tell `idle` apart from `unknown` reads this verdict instead: the
# steering-inbox recovery may press Enter only on a positive idle, so
# collapsing the two would let it type into a pane nothing can read.
window_busy_state() {  # <window> <tail40>
  local w=$1 tail40=$2 task meta verdict
  task=$(window_to_task "$w" "$STATE")
  meta="$STATE/$task.meta"
  if [ -n "$task" ] && [ -f "$meta" ]; then
    verdict=$(fm_busy_classify_meta "$meta" "$task" "$STATE" "$tail40")
  else
    verdict=$(fm_busy_classify "$(window_backend "$w")" "$w" "$(window_harness "$w")" \
      "${task:-unknown}" "$STATE" "$tail40")
  fi
  printf '%s' "${verdict%% *}"
}

# window_is_busy: 0 (busy) iff the task's harness is PROVABLY working. Only an
# exact busy verdict returns 0: idle, unknown, and dead all return 1, so a
# converted adapter whose semantic state is missing, malformed, stale, or
# unverified is treated as not-provably-working and surfaces rather than being
# absorbed.
window_is_busy() {  # <window> <tail40>
  [ "$(window_busy_state "$1" "$2")" = busy ]
}

window_kind() {
  local w=$1 meta kind
  meta=$(fm_backend_meta_for_window "$w" "$STATE" 2>/dev/null || true)
  if [ -n "$meta" ]; then
    kind=$(grep '^kind=' "$meta" | cut -d= -f2- || true)
    [ -n "$kind" ] || kind=ship
    echo "$kind"
    return 0
  fi
  echo unknown
}

# window_backend: the backend recorded in the meta whose window= matches <w>,
# defaulting to tmux (absent backend= means tmux; the P1 compatibility
# contract) when no matching meta carries the field, or none matches at all.
window_backend() {
  local w=$1 meta backend
  meta=$(fm_backend_meta_for_window "$w" "$STATE" 2>/dev/null || true)
  if [ -n "$meta" ]; then
    backend=$(grep '^backend=' "$meta" | cut -d= -f2- || true)
    [ -n "$backend" ] || backend=tmux
    echo "$backend"
    return 0
  fi
  echo tmux
}

window_harness() {
  local w=$1 meta
  meta=$(fm_backend_meta_for_window "$w" "$STATE" 2>/dev/null || true)
  [ -n "$meta" ] || return 0
  grep '^harness=' "$meta" | cut -d= -f2- || true
}

window_label() {
  local w=$1 task
  task=$(window_to_task "$w" "$STATE")
  [ -n "$task" ] && printf 'fm-%s' "$task"
}

# The ONE derivation of a window's per-window marker key: `:`, `/` and `.` become
# `_` so a window name is usable as a filename suffix. Every per-window file the
# watcher keeps is named by it (.hash-, .count-, .stale-, .stale-since-,
# .wedge-escalations-, .paused-*, .writing-*), and live homes hold those markers on
# disk under the current format, so the format lives here alone: a second copy is
# how a future change to it silently orphans a window's markers instead of clearing
# them. The helpers below take the derived key rather than re-deriving it, so one
# poll of one window derives it once.
window_key() {  # <window>
  local key=${1//:/_}
  key=${key//\//_}
  printf '%s' "${key//./_}"
}

# Surface an unacknowledged instruction as one stale wake, exactly once: the
# escalation marker written after the wake suppresses it on later polls.
inbox_steer_escalate() {  # <window> <task> <record> <reason>
  local w=$1 task=$2 rec=$3 reason=$4
  if [ ! -d "${rec%/*}" ] || [ ! -f "$rec" ]; then
    fm_task_inbox_due_action "$STATE" "$task" >/dev/null || true
    return 0
  fi
  fm_wake_append stale "$w" "$reason" || exit 1
  if ! fm_task_inbox_record_escalated "$STATE" "$task" "$rec"; then
    echo "error: stale wake was queued for $task but its inbox escalation marker could not be written" >&2
    exit 1
  fi
  wake "$reason"
}

inbox_steer_escalate_unavailable() {  # <window> <task> <record>
  inbox_steer_escalate "$1" "$2" "$3" \
    "stale: $1 (unread firstmate instruction: $3 is unhandled and the worker's agent has exited or its endpoint is missing, so the doorbell was not typed; recover the worker)"
}

# Surface a ladder whose bookkeeping cannot be persisted while its record stays
# unhandled. Shared by both writers (a delivery attempt and a busy observation),
# because an unwritable ladder means the same thing for either: the ladder can
# never reach escalation, so the failure itself has to be what wakes firstmate
# rather than a silent forever-retry. A record acknowledged or an inbox removed
# underneath the write is the quiet race, not a failure.
inbox_steer_unwritable_ladder() {  # <window> <task> <record>
  local w=$1 task=$2 rec=$3 reason
  if [ ! -f "$rec" ]; then
    fm_task_inbox_due_action "$STATE" "$task" >/dev/null || true
    return 0
  fi
  [ -d "${rec%/*}" ] || return 0
  reason="stale: $w (steering-inbox ladder bookkeeping unwritable: ${rec%/*}/.ring-state cannot be written while $rec stays unhandled; the doorbell cannot advance toward escalation - inspect the inbox directory)"
  fm_wake_append stale "$w" "$reason" || exit 1
  wake "$reason"
}

# Steering-inbox loss detection, one cheap check per recorded window per poll.
# Quiet when healthy: an absent, empty, or handled inbox costs one directory
# glob and produces nothing. When the ladder (fm_task_inbox_due_action, the
# policy owner) reports a due action, a busy pane defers its doorbell but
# keeps counting through fm_task_inbox_busy_action - the record is durable and
# a healthy worker will reach a turn boundary, while one that never does
# surfaces as unreachable past that owner's bound - an idle pane gets one
# delivery attempt, and a spent attempt budget surfaces as an ordinary stale
# wake for stuck-crewmate-recovery, and a pane whose agent is positively dead
# or missing skips the ladder altogether: it is never typed into and surfaces
# as that same stale wake exactly once. If the attempt's ladder write fails while
# its record remains unhandled, that unwritable state surfaces through the same
# stale path instead of silently re-ringing forever; acknowledgement or teardown
# still makes the race quiet. The attempt is data-plane typing or a
# composer-protected skip, never a wake, so normal retries keep the watcher
# blocking. A budget whose every attempt found the composer holding unsent text
# surfaces as a worker that cannot receive messages instead of the generic
# unacknowledged-instruction wake. Runs for secondmates
# too: their pane-staleness exemption is about quiet panes being healthy,
# while an unacknowledged instruction past the ladder is a stuck steer.
inbox_steer_check() {  # <window> <task>
  local w=$1 task=$2 action verb rec count tail40 ring_rc backend agent_state stuck
  local busy_action busy_secs busy_state stuck_kind
  action=$(fm_task_inbox_due_action "$STATE" "$task") || return 0
  verb=${action%% *}
  [ "$verb" != quiet ] || return 0
  rec=${action#* }
  count=
  case "$verb" in
    escalate|stuck|stuck-input)
      count=${rec##* }
      rec=${rec% *}
      ;;
  esac
  backend=$(window_backend "$w")
  agent_state=$(fm_backend_agent_state "$backend" "$w" 2>/dev/null || true)
  case "$agent_state" in
    dead|missing)
      inbox_steer_escalate_unavailable "$w" "$task" "$rec"
      return 0
      ;;
  esac
  tail40=$(fm_backend_capture "$backend" "$w" 40 "$(window_label "$w")" 2>/dev/null) || tail40=
  busy_state=$(window_busy_state "$w" "$tail40")
  if [ "$busy_state" = busy ]; then
    # A busy pane is a reason to DEFER the doorbell, never a reason to stop
    # counting. This branch used to return unconditionally, which is why the
    # 2026-09-20 wedge was invisible: a worker held on a blocking permission
    # dialog reads busy on every poll (its harness opened a turn it can never
    # close), so the ladder never advanced and escalation was unreachable for
    # as long as the pane stayed up. Nothing is typed here either way; the
    # ladder owner decides when an unbroken busy run stops being patience.
    busy_action=$(fm_task_inbox_busy_action "$STATE" "$task" "$rec") || {
      inbox_steer_unwritable_ladder "$w" "$task" "$rec"
      return 0
    }
    case "$busy_action" in
      wedged*)
        busy_secs=${busy_action##* }
        inbox_steer_escalate "$w" "$task" "$rec" \
          "stale: $w (worker unreachable: its agent has been continuously busy for ${busy_secs}s without reaching a turn boundary, so no doorbell could be typed and $rec is still unhandled; this is a worker that cannot accept a message rather than one working slowly - inspect its pane for a blocking prompt or dialog)"
        ;;
    esac
    return 0
  fi
  case "$verb" in
    ring)
      ring_rc=0
      # busy_state is the ring's authority to attempt the own-doorbell
      # recovery, so it is passed exactly as classified: only `idle` acts,
      # and an `unknown` pane keeps deferring.
      fm_task_inbox_ring "$backend" "$w" "$rec" "$(window_label "$w")" "$busy_state" || ring_rc=$?
      if [ "$ring_rc" -eq 3 ]; then
        inbox_steer_escalate_unavailable "$w" "$task" "$rec"
        return 0
      fi
      stuck=0
      stuck_kind=none
      case "$ring_rc" in
        # 4 and 5 both mean firstmate's own doorbell went into this pane and
        # did not clear; 1 means text was already there and firstmate typed
        # nothing. That is the whole separator between a relaunch and a human.
        4|5) stuck=1; stuck_kind=own ;;
        1) stuck=1; stuck_kind=other ;;
      esac
      if ! fm_task_inbox_record_ring "$STATE" "$task" "$rec" "$stuck" "$stuck_kind"; then
        inbox_steer_unwritable_ladder "$w" "$task" "$rec"
      fi
      triage_log "steer-inbox delivery attempt: $task ${rec##*/} result=$ring_rc"
      ;;
    escalate)
      inbox_steer_escalate "$w" "$task" "$rec" \
        "stale: $w (unread firstmate instruction: $rec still unhandled after $count doorbell delivery attempts with an idle pane; inspect the worker)"
      ;;
    stuck)
      inbox_steer_escalate "$w" "$task" "$rec" \
        "stale: $w (worker cannot receive messages: its agent is alive and idle, but every one of $count doorbell attempts found text already sitting in its composer that firstmate never typed, so nothing was typed behind it and nothing was cleared and $rec never reached it; look at the pane before touching it - that text is someone else's half-written command, and Enter would RUN it)"
      ;;
    stuck-input)
      inbox_steer_escalate "$w" "$task" "$rec" \
        "stale: $w (worker cannot receive messages: firstmate's own doorbell went into this idle pane and never cleared across $count attempts, so nothing further typed will reach it; measured twice live, an interrupt does not clear this state either, and relaunch is the recovery - bin/fm-control.sh <task-id> relaunch keeps the local copy, the commits, and $rec, which is still waiting)"
      ;;
  esac
}

# 0 (benign/absorb) if EVERY task in a no-verb "signal:" wake has positive work
# evidence; 1 otherwise. Each task may satisfy the authoritative working proof,
# or an eligible bare turn-end may use the opt-in pane-churn proof below.
#
# OFF unless the home creates config/turnend-churn-absorb. The first two proofs
# read a verdict the harness itself vouches for; this one infers execution from
# rendered bytes, which is weaker, so widening the absorb is a home's choice to
# make rather than a default every fleet inherits. With the flag absent this
# delegates to the unchanged all-tasks authoritative proof.
#
# It exists because the first two are unreachable for a harness whose semantic
# busy state has no verified source: bin/fm-crew-state.sh can only answer unknown
# for such an adapter, crew_is_provably_working is therefore never satisfiable,
# and every worker turn boundary surfaced a wake with nothing to act on - the cost
# scaling with the number of workers in flight. Pane churn needs no harness
# cooperation, so it restores the absorb branch for those adapters without
# fabricating a busy verdict any adapter has not earned.
#
# The evidence is the one the pane-staleness backbone below already trusts for
# liveness: this compares a fresh capture against the .hash- marker that backbone
# recorded on the previous poll, which is why the derivation lives here with the
# marker format rather than in the shared classifier. Absorbing here DEFERS a wake
# rather than swallowing it, and the deferral is BOUNDED: a task's turn-ends may
# ride churn evidence for at most FM_TURNEND_CHURN_ABSORB_SECS, tracked per window
# in .churn-since-, after which the wake surfaces and the window restarts. The
# bound is what keeps churn from muting supervision outright. A pane that renders
# continuously - a clock, a spinner, a shell heartbeat, a harness that leaves a
# background renderer alive after its agent yields - never presents the two
# identical consecutive hashes the staleness backbone needs either, so without the
# bound a worker that had genuinely stopped behind such a renderer would be
# deferred here forever with no fallback path left to surface it. Churn and
# staleness read the same pane, so neither can be the other's only backstop.
# Within the bound, an ordinary crew that stops renders nothing more, its pane
# hash stops moving, and the staleness backbone surfaces it within a couple of
# polls; any captain-relevant status verb still surfaces immediately through
# signal_files_actionable. That is why this widens the proof instead of
# bounding the wake rate, which would have suppressed genuinely stopped workers.
#
# Every negative outcome returns 1, so absence of evidence surfaces exactly as
# before: any batch that references a secondmate, an unresolvable task, a task
# with no uniquely attributable recorded endpoint, no previous hash to compare
# against (nothing has been polled yet), a capture that fails or comes back empty,
# an exhausted deferral bound, and of course an unchanged pane. Any .status file
# also returns 1: an authored append is content the
# supervisor may need to read, so only the mechanical turn-end marker gets the
# fallback.
#
# NOT a pure read: one bounded pane capture per referenced task that lacks
# authoritative proof. Once EVERY task passes, each churn-proven pane's prior
# .stale- classification and wedge-escalation count are cleared because churn
# begins a new quiet interval; retaining either would make the new interval
# inherit the prior one. Reached only for a non-afk, no-captain-verb signal, so
# it never runs on the ordinary per-wake path.
signal_turnend_panes_churned() {  # <file> ...
  [ -e "$CONFIG/turnend-churn-absorb" ] || return 1
  local f base task meta kind w key backend label terminal prev now since now_s absorb_secs marker age
  local rec_task task_index i j count hash_file hash_bytes created
  local max_absorb_secs=9223372036854775807
  local -a signal_tasks=() signal_statuses=() snapshot_tasks=() snapshot_kinds=()
  local -a snapshot_windows=() snapshot_keys=() snapshot_backends=() snapshot_labels=()
  local -a signal_indexes=() churn_indexes=() churned_keys=() missing_keys=() created_keys=()
  [ "$#" -gt 0 ] || return 1
  for f in "$@"; do
    base=${f##*/}
    case "$base" in
      *.status)     return 1 ;;
      *.turn-ended) task=${base%.turn-ended}; kind=turn-ended ;;
      *)            return 1 ;;
    esac
    [ -n "$task" ] || return 1
    task_index=-1
    for ((i = 0; i < ${#signal_tasks[@]}; i++)); do
      [ "${signal_tasks[$i]}" = "$task" ] && { task_index=$i; break; }
    done
    if [ "$task_index" -lt 0 ]; then
      signal_tasks+=("$task")
      [ "$kind" = status ] && signal_statuses+=(1) || signal_statuses+=(0)
    elif [ "$kind" = status ]; then
      signal_statuses[task_index]=1
    fi
  done
  for meta in "$STATE"/*.meta; do
    [ -e "$meta" ] || continue
    rec_task=${meta##*/}
    rec_task=${rec_task%.meta}
    kind=$(fm_meta_get "$meta" kind)
    backend=$(fm_backend_of_meta "$meta")
    if [ "$backend" = orca ]; then
      terminal=$(fm_meta_get "$meta" terminal)
      w=${terminal:-$(fm_meta_get "$meta" window)}
    else
      w=$(fm_meta_get "$meta" window)
    fi
    key=
    [ -n "$w" ] && key=$(window_key "$w")
    label="fm-$rec_task"
    snapshot_tasks+=("$rec_task")
    snapshot_kinds+=("$kind")
    snapshot_windows+=("$w")
    snapshot_keys+=("$key")
    snapshot_backends+=("$backend")
    snapshot_labels+=("$label")
  done
  # These linear lookups deliberately support stock macOS Bash 3.2.57, enforced
  # by macos-stock-bash, and this repository uses no associative arrays in bin/
  # or tests/. A batch is normally one to three tasks and captures dominate its
  # cost; indexed lookup is the upgrade path if coalesced batches grow large.
  for task in "${signal_tasks[@]}"; do
    task_index=-1
    for ((i = 0; i < ${#snapshot_tasks[@]}; i++)); do
      [ "${snapshot_tasks[$i]}" = "$task" ] && { task_index=$i; break; }
    done
    [ "$task_index" -ge 0 ] || return 1
    w=${snapshot_windows[$task_index]}
    key=${snapshot_keys[$task_index]}
    [ -n "$w" ] && [ -n "$key" ] || return 1
    count=0
    for ((j = 0; j < ${#snapshot_keys[@]}; j++)); do
      [ "${snapshot_keys[$j]}" = "$key" ] && count=$((count + 1))
    done
    [ "$count" -eq 1 ] || return 1
    signal_indexes+=("$task_index")
  done
  for task_index in "${signal_indexes[@]}"; do
    [ "${snapshot_kinds[$task_index]}" != secondmate ] || return 1
  done
  for ((i = 0; i < ${#signal_tasks[@]}; i++)); do
    task=${signal_tasks[$i]}
    crew_is_provably_working "$task" && continue
    task_index=${signal_indexes[$i]}
    churn_indexes+=("$task_index")
  done
  [ "${#churn_indexes[@]}" -gt 0 ] || return 0
  [[ $TURNEND_CHURN_ABSORB_SECS =~ ^[1-9][0-9]*$ ]] || return 1
  if [ "${#TURNEND_CHURN_ABSORB_SECS}" -gt "${#max_absorb_secs}" ] \
    || { [ "${#TURNEND_CHURN_ABSORB_SECS}" -eq "${#max_absorb_secs}" ] \
      && [[ $TURNEND_CHURN_ABSORB_SECS -gt $max_absorb_secs ]]; }; then
    return 1
  fi
  absorb_secs=$((10#$TURNEND_CHURN_ABSORB_SECS))
  for task_index in "${churn_indexes[@]}"; do
    w=${snapshot_windows[$task_index]}
    key=${snapshot_keys[$task_index]}
    backend=${snapshot_backends[$task_index]}
    label=${snapshot_labels[$task_index]}
    hash_file="$STATE/.hash-$key"
    hash_bytes=$(LC_ALL=C wc -c 2>/dev/null < "$hash_file") || return 1
    hash_bytes=${hash_bytes//[[:space:]]/}
    [ "$hash_bytes" = 32 ] || return 1
    prev=$(cat "$hash_file" 2>/dev/null) || return 1
    [[ $prev =~ ^[0-9a-f]{32}$ ]] || return 1
    now=$(fm_backend_capture "$backend" "$w" 40 "$label" 2>/dev/null) || return 1
    [ -n "$now" ] || return 1
    [ "$(printf '%s' "$now" | hash_pane)" != "$prev" ] || return 1
    churned_keys+=("$key")
  done
  # Enforce the deferral bound BEFORE any .stale- state is touched, so a wake that
  # surfaces here leaves the staleness backbone's own classification alone.
  now_s=$(date +%s)
  for key in "${churned_keys[@]}"; do
    marker="$STATE/.churn-since-$key"
    if [ ! -e "$marker" ]; then
      [ ! -L "$marker" ] || return 1
      missing_keys+=("$key")
      continue
    fi
    since=$(cat "$marker" 2>/dev/null) || return 1
    [[ $since =~ ^(0|[1-9][0-9]*)$ ]] || return 1
    if [ "${#since}" -gt "${#now_s}" ] \
      || { [ "${#since}" -eq "${#now_s}" ] && [[ $since > $now_s ]]; }; then
      return 1
    fi
    age=$((10#$now_s - 10#$since))
    if [ "$age" -ge "$absorb_secs" ]; then
      rm -f "$marker"
      return 1
    fi
  done
  for key in "${missing_keys[@]+"${missing_keys[@]}"}"; do
    marker="$STATE/.churn-since-$key"
    if (set -C; printf '%s' "$now_s" > "$marker") 2>/dev/null; then
      created_keys+=("$key")
      continue
    fi
    for created in "${created_keys[@]+"${created_keys[@]}"}"; do
      rm -f "$STATE/.churn-since-$created"
    done
    return 1
  done
  for key in "${churned_keys[@]}"; do
    if ! rm -f "$STATE/.stale-$key" "$STATE/.wedge-escalations-$key" "$STATE/.wedge-dead-$key"; then
      for created in "${created_keys[@]+"${created_keys[@]}"}"; do
        rm -f "$STATE/.churn-since-$created"
      done
      return 1
    fi
  done
  return 0
}

recorded_windows() {
  local meta w seen=
  for meta in "$STATE"/*.meta; do
    [ -e "$meta" ] || continue
    w=$(fm_backend_target_of_meta "$meta")
    [ -n "$w" ] || continue
    case "$seen" in
      *"|$w|"*) continue ;;
    esac
    seen="$seen|$w|"
    printf '%s\n' "$w"
  done
}

# Print the oldest structurally valid ACTIONABLE row in a local secondmate's
# foreign queue. A stale recheck that explicitly identifies itself as a declared
# external-wait pause is not evidence that the mate's wake loop is stuck: the
# pause cadence already owns that bounded visibility, and blocked waits remain
# actionable because they do not carry this declaration. This is a read-only
# observation: the receiving home owns acknowledgement and this parent never
# changes the row or the foreign queue.
secondmate_oldest_queue_row() {  # <queue-path>
  local queue=$1
  [ -f "$queue" ] && [ ! -L "$queue" ] || return 0
  awk -F '\t' '
    function declared_external_pause(kind, payload) {
      return kind == "stale" \
        && payload ~ /^stale: .*\(paused [0-9]+s, awaiting external - declared (pause,|paused\))/
    }
    NF >= 5 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ \
      && !declared_external_pause($3, $5) {
      if (!found || $2 < seq) {
        found = 1
        seq = $2
        row = $0
      }
    }
    END { if (found) print row }
  ' "$queue" 2>/dev/null || true
}

# 0 iff <task> is demonstrably inside an active turn, through the watcher's own
# busy-state knowledge: an exact busy verdict from the semantic contract, bounded
# by the same BUSY_TURN_MAX_SECS that stops a busy pane from proving liveness
# forever. A mate mid-turn has not stopped draining its queue - it simply drains
# between turns - so this gate, not the elapsed interval, is what separates a
# healthy mate from a frozen wake loop. The bound is measured on <idle>, how long
# the queue's drain position has not moved, because a mate's turns end in its own
# home and this home holds no completed-turn evidence to age them by
# (busy_turn_over_age, whose spawn-record fallback would age every mate from its
# launch). Any absence of proof (no window, a failed capture, an idle or unknown
# verdict, a queue frozen past the bound) is NOT an active turn, so a frozen
# queue still escalates.
secondmate_in_active_turn() {  # <window> <idle>
  local w=$1 idle=$2 tail40
  [ -n "$w" ] || return 1
  [ "$idle" -lt "$BUSY_TURN_MAX_SECS" ] || return 1
  tail40=$(fm_backend_capture "$(window_backend "$w")" "$w" 40 "$(window_label "$w")" 2>/dev/null) || return 1
  window_is_busy "$w" "$tail40"
}

# Surface one durable parent check when the foreign queue's drain position has
# not moved for the bounded interval. The progress marker records that position
# as the same epoch-sequence row identity the stall receipts use, so the timer
# restarts whenever a different row becomes the oldest actionable one - as the
# mate drains, and as a queue reprovisioned under the same task id starts its
# own generation of rows at whatever sequence it restarts, and neither is a
# continued no-progress episode; row creation time belongs to that identity but
# never to the interval. A moved position ends an alerted episode and starts a
# new observation interval, so a newly-oldest row cannot alert immediately while
# a later genuine freeze remains visible. A mate demonstrably inside an active
# turn defers its escalation, but only while this same interval is under
# BUSY_TURN_MAX_SECS, so a turn that never ends cannot hide a frozen queue.
# Receipts close the append-before-marker crash window without changing the
# foreign queue.
secondmate_wake_stall_tick() {
  local now=$(( $(date +%s) )) threshold=$SECONDMATE_WAKE_STALL_SECS
  local meta task kind remote_host home queue row epoch seq row_key marker progress_marker progress observed_at observed_key
  local receipt receipt_dir notify_key queued idle reason episode_alerted
  # Endpoint metadata admits this queue-loop check; secondmate-liveness owns registered mates whose endpoint is missing or dead.
  for meta in "$STATE"/*.meta; do
    [ -e "$meta" ] || continue
    kind=$(fm_meta_get "$meta" kind)
    [ "$kind" = secondmate ] || continue
    remote_host=$(fm_meta_get "$meta" remote_host)
    [ -z "$remote_host" ] || continue
    task=${meta##*/}
    task=${task%.meta}
    case "$task" in ''|*[!A-Za-z0-9._-]*) continue ;; esac
    home=$(fm_meta_get "$meta" home)
    [ -n "$home" ] || continue
    [ -f "$home/.fm-secondmate-home" ] && [ ! -L "$home/.fm-secondmate-home" ] || continue
    [ "$(cat "$home/.fm-secondmate-home" 2>/dev/null || true)" = "$task" ] || continue
    queue="$home/state/.wake-queue"
    row=$(secondmate_oldest_queue_row "$queue")
    marker="$STATE/.secondmate-wake-stall-$task"
    progress_marker="$STATE/.secondmate-wake-progress-$task"
    receipt_dir="$STATE/.secondmate-wake-stall-receipts/$task"
    if [ -z "$row" ]; then
      rm -f "$marker" "$progress_marker"
      if [ -e "$receipt_dir" ] || [ -L "$receipt_dir" ]; then
        [ -d "$receipt_dir" ] && [ ! -L "$receipt_dir" ] || return 1
        rm -rf -- "$receipt_dir" || return 1
      fi
      continue
    fi
    IFS=$(printf '\t') read -r epoch seq _row_kind _row_key _row_payload <<EOF
$row
EOF
    case "$epoch" in ''|*[!0-9]*) continue ;; esac
    case "$seq" in ''|*[!0-9]*) continue ;; esac
    row_key="$epoch-$seq"
    episode_alerted=0
    if [ -e "$marker" ] || [ -L "$marker" ]; then
      [ -f "$marker" ] && [ ! -L "$marker" ] || return 1
      episode_alerted=1
    fi
    progress=$(cat "$progress_marker" 2>/dev/null || true)
    observed_at=${progress%%[[:space:]]*}
    observed_key=${progress#*[[:space:]]}
    if [ "$observed_at" = "$progress" ]; then
      observed_key=
    else
      observed_key=${observed_key%%[[:space:]]*}
    fi
    case "$observed_at" in ''|*[!0-9]*) observed_at= ;; esac
    case "$observed_key" in ''|*[!0-9-]*) observed_key= ;; esac
    if [ -z "$observed_at" ] || [ -z "$observed_key" ] \
      || [ "$now" -lt "$observed_at" ] || [ "$row_key" != "$observed_key" ]; then
      fm_wake_secondmate_progress_marker_write "$task" "$now" "$row_key" || return 1
      [ "$episode_alerted" -eq 0 ] || rm -f "$marker" || return 1
      continue
    fi
    [ "$episode_alerted" -eq 0 ] || continue
    idle=$((now - observed_at))
    [ "$idle" -ge "$threshold" ] || continue
    ! secondmate_in_active_turn "$(fm_backend_target_of_meta "$meta")" "$idle" || continue
    receipt="$receipt_dir/$row_key"
    if [ "$(cat "$receipt" 2>/dev/null || true)" = "$row_key" ]; then
      fm_wake_secondmate_stall_marker_write "$task" "$row_key" || return 1
      continue
    fi
    notify_key="secondmate-wake-loop-$task-$row_key"
    reason="check: secondmate wake-loop stalled: mate=$task row=$seq idle=${idle}s"
    queued=$(fm_wake_queued_keys check)
    if ! printf '%s\n' "$queued" | grep -Fx "$notify_key" >/dev/null 2>&1; then
      fm_wake_append check "$notify_key" "$reason" || return 1
    fi
    fm_wake_secondmate_stall_receipt_write "$task" "$row_key" || return 1
    fm_wake_secondmate_stall_marker_write "$task" "$row_key" || return 1
    wake "$reason"
  done
  return 0
}

# Idle-fleet detection: a home with a free task slot and dispatchable queued work
# should not be able to go quiet. bin/fm-idle-fleet-lib.sh owns what the
# condition is, how each of its three numbers is read, and why the detector is
# hosted here rather than in the away-mode daemon; this function owns only the
# cadence, the sustain window, the re-surface window, and the wake.
#
# The episode model is two markers. `.idle-fleet-since` holds the epoch the
# condition first held continuously, and it is what makes a normal gap between
# one task landing and the next dispatch silent: the condition has to survive
# IDLE_FLEET_SECS before anything is raised. `.idle-fleet-alerted` holds the
# epoch of the last alarm in that episode, so a condition that keeps holding
# re-surfaces once per IDLE_FLEET_RESURFACE_SECS instead of once per scan. The
# moment the condition stops holding - a dispatch, a drained queue, a slot
# filling - both markers go and the next episode starts its window from scratch.
#
# Detection only. Nothing here dispatches, transitions a backlog item, or touches
# a task; the wake exists so firstmate decides, under the lifecycle, whether to
# start anything.
idle_fleet_tick() {
  local now since alerted idle reason key queued status
  [ "$(age_of "$STATE/.last-idle-fleet-scan")" -ge "$IDLE_FLEET_SCAN_SECS" ] || return 0
  # A state directory this cannot write cannot hold the episode markers below
  # either, so the detector would run blind rather than degraded. Fail the tick
  # and let the poll loop report it, exactly as the other marker writers do.
  touch "$STATE/.last-idle-fleet-scan" || return 1
  now=$(date +%s)

  fm_idle_fleet_condition "$STATE" "$CONFIG" "$FM_HOME"
  status=$?
  case "$status" in
    0) ;;
    2)
      # A capacity that cannot be read is refused rather than defaulted around,
      # and it is reported once per queued record: silently narrowing the
      # detector is the failure this whole check exists to remove. Nothing was
      # evaluated, so any open episode goes with it; the repaired detector then
      # serves a fresh window rather than maturing one nobody verified.
      rm -f "$STATE/.idle-fleet-since" "$STATE/.idle-fleet-alerted"
      reason="check: fleet idle detector disabled: $CONFIG/fleet-capacity is not one positive integer"
      queued=$(fm_wake_queued_keys check)
      if ! printf '%s\n' "$queued" | grep -Fx idle-fleet-config >/dev/null 2>&1; then
        fm_wake_append check idle-fleet-config "$reason" || return 1
        wake "$reason"
      fi
      return 0
      ;;
    3)
      # The backlog tool is the only thing that can answer "is there work to
      # start", and bin/fm-bootstrap.sh's MISSING diagnostic already owns telling
      # the operator it is unavailable. A second wake for the same fact would
      # report it on two cadences, so this stays a triage-log line.
      # An open episode is left exactly as it was, neither advanced nor reset:
      # the free slot half WAS verified before this read, and resetting on every
      # flaky read would let an intermittent backlog suppress the alarm forever.
      triage_log "idle-fleet detection skipped: the ready queue could not be read"
      return 0
      ;;
    *)
      rm -f "$STATE/.idle-fleet-since" "$STATE/.idle-fleet-alerted"
      return 0
      ;;
  esac

  since=$(cat "$STATE/.idle-fleet-since" 2>/dev/null || true)
  case "$since" in ''|*[!0-9]*) since= ;; esac
  # A marker dated in the future is a clock the scan cannot reason about; restart
  # the window rather than maturing an episode that never actually held.
  if [ -z "$since" ] || [ "$since" -gt "$now" ]; then
    printf '%s\n' "$now" > "$STATE/.idle-fleet-since" || return 1
    rm -f "$STATE/.idle-fleet-alerted"
    return 0
  fi
  idle=$((now - since))
  [ "$idle" -ge "$IDLE_FLEET_SECS" ] || return 0

  alerted=$(cat "$STATE/.idle-fleet-alerted" 2>/dev/null || true)
  case "$alerted" in ''|*[!0-9]*) alerted= ;; esac
  if [ -n "$alerted" ] && [ "$alerted" -le "$now" ] \
    && [ "$((now - alerted))" -lt "$IDLE_FLEET_RESURFACE_SECS" ]; then
    return 0
  fi

  key='idle-fleet'
  reason="check: fleet idle with ready work: in-progress=$FM_IDLE_FLEET_IN_PROGRESS capacity=$FM_IDLE_FLEET_CAPACITY ready=$FM_IDLE_FLEET_READY idle=${idle}s"
  queued=$(fm_wake_queued_keys check)
  if printf '%s\n' "$queued" | grep -Fx "$key" >/dev/null 2>&1; then
    # An unhandled alarm for this condition is already durable; a second record
    # says nothing the first does not.
    return 0
  fi
  fm_wake_append check "$key" "$reason" || return 1
  printf '%s\n' "$now" > "$STATE/.idle-fleet-alerted" || return 1
  wake "$reason"
}

# Unrecorded-PR detection: bin/fm-unrecorded-pr-lib.sh owns what the condition
# is (a task of this home whose branch has an open PR while its record carries
# no pr=) and how its two sides are read; this function owns only the cadence,
# the per-task re-surface window, and the wake. It lives in this watcher for the
# reason bin/fm-idle-fleet-lib.sh gives: the watcher runs attended and as the
# away daemon's child, and the daemon escalates every `check` wake, so one
# implementation covers the away window where an unwatched PR once went red.
#
# The episode is one marker per task, `.unrecorded-pr-<task>`, holding the PR
# URL and the epoch of its last wake. A still-queued wake for the task is never
# repeated; a handled one that is still true re-surfaces once per
# UNRECORDED_PR_RESURFACE_SECS, and at once when the PR itself changed. A task
# whose condition stopped holding - its PR recorded, closed, or merged, or the
# task gone - loses its marker.
#
# Detection only. Nothing here records pr= or arms a merge poll: the wake names
# the task and the PR so firstmate verifies it and records it through
# bin/fm-pr-check.sh.
unrecorded_pr_tick() {
  local now findings status task url branch marker alerted_url alerted_at key reason queued seen="" f first=""
  [ "$(age_of "$STATE/.last-unrecorded-pr-scan")" -ge "$UNRECORDED_PR_SCAN_SECS" ] || return 0
  touch "$STATE/.last-unrecorded-pr-scan" || return 1
  now=$(date +%s)
  findings=$(fm_unrecorded_pr_scan "$STATE")
  status=$?
  if [ "$status" -ne 0 ]; then
    # An unreachable forge is not "no open PRs": keep every open episode as it
    # was and say so in the triage log rather than waking anyone.
    triage_log "unrecorded-PR detection skipped: the forge could not be queried"
    return 0
  fi
  queued=$(fm_wake_queued_keys check)
  while IFS="$(printf '\t')" read -r task url branch; do
    [ -n "$task" ] && [ -n "$url" ] || continue
    seen="$seen $task "
    key="unrecorded-pr:$task"
    marker="$STATE/.unrecorded-pr-$task"
    if printf '%s\n' "$queued" | grep -Fx "$key" >/dev/null 2>&1; then
      continue
    fi
    alerted_url=$(cut -f1 "$marker" 2>/dev/null || true)
    alerted_at=$(cut -f2 "$marker" 2>/dev/null || true)
    case "$alerted_at" in ''|*[!0-9]*) alerted_at= ;; esac
    if [ "$alerted_url" = "$url" ] && [ -n "$alerted_at" ] && [ "$alerted_at" -le "$now" ] \
      && [ "$((now - alerted_at))" -lt "$UNRECORDED_PR_RESURFACE_SECS" ]; then
      continue
    fi
    reason="check: open PR not recorded: $task $url (branch $branch); verify it is this task's work, then record it with bin/fm-pr-check.sh"
    fm_wake_append check "$key" "$reason" || return 1
    printf '%s\t%s\n' "$url" "$now" > "$marker" || return 1
    [ -n "$first" ] || first=$reason
  done <<EOF_FINDINGS
$findings
EOF_FINDINGS
  for f in "$STATE"/.unrecorded-pr-*; do
    [ -f "$f" ] || continue
    task=${f##*/.unrecorded-pr-}
    case "$seen" in *" $task "*) ;; *) rm -f "$f" ;; esac
  done
  # Every finding is already durable, so one wake presents them all; wake()
  # ends the cycle, which is why it comes after the prune.
  [ -z "$first" ] || wake "$first"
  return 0
}

# Consecutive wedge-escalation count for a window past FM_WEDGE_DEMAND_INSPECT_COUNT
# (default 3): a pane that keeps re-wedging on the SAME stale hash - each
# escalation gets absorbed again as "still validating" one poll later, since the
# hash never changes - can otherwise repeat forever with no signal that this is
# no longer a one-off. At the threshold, wedge_timer_check appends a
# "demand-deep-inspection" marker to the wake payload so the wake reason itself
# (not just repetition the supervisor has to notice on its own) forces a closer
# look instead of another routine supervision resume. Reset wherever a window's
# pane/hash state resets to genuinely active (see the two rm-on-reset call sites
# below).
FM_WEDGE_DEMAND_INSPECT_COUNT=${FM_WEDGE_DEMAND_INSPECT_COUNT:-3}

# One bounded re-surface for a pane the watcher is deliberately absorbing, so no
# absorb can rot invisibly. <age> is how long the current absorb has held and
# <throttle> is the per-window marker whose mtime records the last re-surface, so
# once past PAUSE_RESURFACE_SECS the pane wakes once per window rather than every
# poll. An optional <scope> binds that cadence to its current declaration; callers
# without a scoped declaration keep the timestamp body. Shared by the
# declared-pause absorb and the worktree-write deferral so the two cadences cannot
# drift apart; each caller owns its own marker and reason.
# Returns without waking while either the absorb or the throttle is inside the
# window; wake() itself exits the cycle, exactly as it does inline. An optional
# <min-age> replaces the cadence as the absorb-age gate for one call (0 lets a
# declared `until` time that has just passed re-surface at once), while the
# throttle keeps the cadence between repeats.
resurface_absorbed() {  # <window> <throttle-marker> <age> <reason> [scope] [min-age]
  local win=$1 throttle=$2 age=$3 reason=$4 scope=${5-} min_age=${6:-$PAUSE_RESURFACE_SECS}
  if [ -z "$scope" ] || [ ! -e "$throttle" ] \
    || [ "$(cat "$throttle" 2>/dev/null || true)" = "$scope" ]; then
    [ "$age" -ge "$min_age" ] || return 0
    [ "$(age_of "$throttle")" -ge "$PAUSE_RESURFACE_SECS" ] || return 0   # 999999 when no prior re-surface
  fi
  fm_wake_append stale "$win" "$reason" || exit 1
  if [ -n "$scope" ]; then printf '%s' "$scope" > "$throttle"; else date +%s > "$throttle"; fi
  wake "$reason"
}

# Defer ONE wedge escalation for a pane that went quiet while its own task
# worktree is demonstrably still being written (crew_worktree_written_since in
# fm-classify-lib.sh). The pane and the run step both say nothing is happening;
# the worktree says otherwise, and files appearing in it is the harder signal to
# fake, so the escalation is deferred rather than fired. Deliberately a DEFERRAL,
# not a cancellation: the idle timer restarts, so the next window probes again,
# and a .writing-since-<key> marker ages the whole deferral chain so the pane
# still re-surfaces once every PAUSE_RESURFACE_SECS through the shared
# resurface_absorbed above - literally the same bounded cadence a declared pause
# uses, throttled by its own .writing-resurfaced-<key> marker - and a crew whose
# worktree churns without real progress cannot stay invisible. The escalation
# counter is left alone: it is neither advanced (this is not an escalation) nor
# reset (a later genuine escalation must still carry the demand-deep-inspection
# history it had already earned).
wedge_defer_writing() {  # <window> <since-file> <triage-label> <idle-age>
  local win=$1 since_file=$2 label=$3 age=$4 key wsf wage
  key=$(window_key "$win")
  wsf="$STATE/.writing-since-$key"
  [ -e "$wsf" ] || date +%s > "$wsf"
  wage=$(age_of "$wsf")
  date +%s > "$since_file"
  resurface_absorbed "$win" "$STATE/.writing-resurfaced-$key" "$wage" \
    "stale: $win (idle ${age}s, writing its worktree for ${wage}s, rechecked on a long cadence not a wedge; confirm the writes are real progress)"
  triage_log "absorbed $label (worktree written since the idle window opened, idle ${age}s): $win"
}

# Drop a window's write-deferral chain wherever its stale bookkeeping resets, so
# the bounded re-surface cadence is measured from the CURRENT quiet stretch and a
# long-finished one cannot make the next deferral resurface immediately.
clear_write_tracking() {  # <window-key>
  local key=$1
  rm -f "$STATE/.writing-since-$key" "$STATE/.writing-resurfaced-$key"
}

# --- a worker whose turn ended while its own run is still in flight ---------
#
# THE PAIRING. A held build slot proves WORK is progressing; it does NOT prove
# an AGENT is attached to that work, and every part of this section exists
# because those two were read as one. On 2026-09-21 a worker launched a test
# run, declared the wait and ended its turn: the run finished, its result sat
# uncollected, and six stale escalations against that lane were dismissed on the
# strength of the lock alone. The detector was right every time. On 2026-09-22
# the same shape cost more - the worker's bare background job DIED with the turn
# that launched it, so there was no result to collect at all, and firstmate,
# reading a declared wait that named only a harness-internal job id, instructed
# the worker to let that dead job finish.
#
# So the work half and the agent half are established SEPARATELY here:
#   work  - crew_task_shell_running, a live build-slot holder taken inside this
#           task's own worktree (bin/fm-classify-lib.sh owns the probe).
#   agent - a POSITIVE `idle` semantic busy verdict, which is the turn-ended
#           truth. Deliberately not `not busy`: `unknown` is not evidence of
#           anything, and treating it as a finished turn is how a lane that is
#           merely waiting with its agent present would be alarmed on. It is
#           also deliberately not state/<id>.turn-ended, a wake NOTIFICATION
#           the watcher owns rather than current state (bin/fm-busy-lib.sh).
#
# Neither answer alone holds or fires anything, and the outcome is never to
# suppress the alarm (which would have silenced a true one here) and never to
# relaunch (which kills a lane that is mid-test). It is one of two:
#   a run still in flight        -> HOLD the ladder, long cadence, naming the
#                                   holder's pid, command and elapsed time.
#   that held run now gone       -> surface AT ONCE: the result is sitting there
#                                   with nobody attached to collect it.
# Anything else falls through untouched, so a quiet worker with no run of its own
# still reaches the ordinary ladder it always did.
# A declared wait whose subject cannot be CHECKED is handled outside this triage,
# as an annotation on the recheck reason a declared wait already gets: that
# cadence has its own owner (handle_paused_stale), and an unnamed subject is not
# grounds to take it away - surfacing from here instead replaced the established
# contract for every ordinary pause, a dead-agent declared hold included.
# A verifiable declared wait with no run of its own is unchanged - it keeps the
# ordinary long pause cadence, which is what a healthy declared wait has always
# had.

# WHAT HOLDING THE LADDER COSTS, considered and accepted. While the hold stands,
# a run that has FROZEN while still owning its slot no longer wedge-escalates on
# FM_STALE_ESCALATE_SECS; it waits for the FM_PAUSE_RESURFACE_SECS recheck, whose
# reason carries the holder's elapsed time precisely so a long run can be told
# from a stuck one. Nothing here can separate the two from the lock alone - a
# frozen process holds its slot exactly as a working one does - and both
# alternatives are worse in the direction that already cost real work: capping
# the hold on elapsed time escalates legitimate long suites, and not holding at
# all is the six false escalations this exists to remove. A frozen run is still
# caught the moment it dies, because losing the slot surfaces the uncollected
# result at once, and the declared-wait path has always given a held-up lane this
# same cadence.
#
# WHICH HARNESSES THIS REACHES, and why that is the right way round. The agent
# half needs a POSITIVE idle, so this triage is live exactly where the busy
# contract can produce one: any adapter with a trusted semantic record (claude,
# gemini, pi/pi-signed, omp, opencode), plus the cursor transcript, the muse
# session log, and the Grok rendered fallback. Codex, standalone Kimi, Rovo and
# AGY classify `unknown` rather than idle (bin/fm-busy-lib.sh owns why for each),
# so a lane on one of those falls through here untouched and keeps the ordinary
# ladder. That is the deliberate direction: declining to claim a finished turn
# costs a late notice, while guessing one would hold a real wedge off the ladder
# indefinitely. An adapter earns this detector by earning an idle verdict, not by
# adding a special case here.
#
# THE RUN, NOT ONE HOLD. A holder record is one slot hold, and one run can take
# many: bin/fm-test-run.sh takes the lock once per script, and a worker's own
# `for ...; do mutex ...; done` does the same under the one-mutex-per-run rule.
# Between two holds - and for as long as the next one queues behind other lanes
# for a slot - such a run holds nothing, so reading one holder's disappearance as
# "the run finished" reported live per-script runs as finished on two lanes
# within an hour of this detector shipping. Each sighting therefore also records
# the RUN that took the hold: the holder's ancestors inside the holder's own
# process group (task_shell_run_record), and the run is over only once none of
# them is alive under the identity it was recorded with. A per-script runner, a
# worker's loop shell and a harness's per-command wrapper all sit in that group,
# and all end when the run ends, so the genuine finished run still surfaces at
# once. Ancestors, not the whole group: a stray background job left in the group
# is not the run, and must not hold a finished result off the supervisor.
# The group is trusted only when it is NOT its terminal's foreground group. A
# harness that runs commands inside its own agent's process group puts the agent
# itself among those ancestors, alive for as long as the lane is, and in a pane
# that group is the terminal's foreground one; recording nothing there keeps the
# single-hold reading below rather than holding a finished run forever. An agent
# that runs its commands in its own group with no controlling terminal at all is
# the case this cannot tell apart: its finished run is held on the long
# FM_PAUSE_RESURFACE_SECS recheck instead of surfacing at once.
# That ancestry comes from a process table read just BEFORE the slots, never
# from a live read after them. A per-script hold is often seen in its last
# moment, and by a later read it has ended: its run was then recorded as that
# hold alone, and the next poll to land between two holds reported the live
# runner's run as finished - on a stock-bash lane twice in half an hour, each
# time naming a hold seen at about its script's whole runtime. Read first, the
# table has every holder that already existed when the slots were read. A holder
# it does not have - one whose whole hold fell inside the slot read - is not
# evidence about any run, so it leaves the recorded run as it was rather than
# replacing it with a run that has already ended.

# The machine's build slots, read ONCE per poll and shared by every window of
# that poll (crew_task_shell_running's snapshot argument owns why), and the
# process table read just before them (see THE RUN, NOT ONE HOLD above). Empty
# slots mean a free machine, which is a real negative; unset means this poll has
# not read them yet.
TASK_SHELL_HOLDERS=
TASK_SHELL_PROCS=
TASK_SHELL_HOLDERS_READ=1

# Populates TASK_SHELL_PROCS and TASK_SHELL_HOLDERS in place, in that order.
# Deliberately NOT a function that prints its answer: every caller would then
# have to run it in a command substitution, whose assignments are discarded with
# the subshell, so the cache would never survive its first use and the slots
# would be re-read once per window per poll.
task_shell_holders_read() {
  local bound
  [ "$TASK_SHELL_HOLDERS_READ" -ne 0 ] || return 0
  bound=$FM_TASK_SHELL_TIMEOUT
  case "$bound" in ''|*[!0-9]*|0) bound=10 ;; esac
  TASK_SHELL_PROCS=$(ps -Ao pid=,ppid=,pgid=,tpgid= 2>/dev/null || true)
  TASK_SHELL_HOLDERS=$(fm_run_timed "$bound" \
    "$FM_TASK_SHELL_LOCK_BIN" --holders 2>/dev/null || true)
  TASK_SHELL_HOLDERS_READ=0
}

# Drop a window's turn-ended-with-a-run-in-flight chain. Called wherever the
# stale bookkeeping resets, so a new quiet stretch never inherits a finished
# chain's cadence - and, critically, so a worker that came back and collected
# its own result leaves nothing behind that would later read as uncollected.
clear_task_shell_tracking() {  # <window-key>
  local key=$1
  rm -f "$STATE/.taskshell-since-$key" "$STATE/.taskshell-resurfaced-$key" \
    "$STATE/.taskshell-holder-$key" "$STATE/.taskshell-run-$key"
}

# Record the run behind <holder-detail> (crew_task_shell_running's
# `pid <pid>, ...`) in <run-file>: a `holder<TAB><pid>` line, then one
# `<pid><TAB><identity>` line per ancestor of the holder inside the holder's own
# process group, nearest first, found in this poll's TASK_SHELL_PROCS. Walked
# only when the holder changes, so a run that keeps one hold costs this nothing
# after its first sighting. Records no ancestors when that group is its
# terminal's foreground group (see THE RUN, NOT ONE HOLD above), and the
# single-hold reading applies. 1, leaving <run-file> untouched, when the table
# does not have the holder at all.
task_shell_run_record() {  # <run-file> <holder-detail>
  local file=$1 detail=$2 hpid chain p identity tmp
  hpid=${detail#pid }
  hpid=${hpid%%,*}
  case "$hpid" in ''|*[!0-9]*) rm -f "$file"; return 0 ;; esac
  [ "$(sed -n '1p' "$file" 2>/dev/null)" = "holder"$'\t'"$hpid" ] && return 0
  chain=$(printf '%s\n' "$TASK_SHELL_PROCS" | awk -v start="$hpid" '
    { parent[$1] = $2; grp[$1] = $3; term[$1] = $4 }
    END {
      if (!(start in grp)) exit 1
      group = grp[start]
      if (group + 0 <= 1 || group == term[start]) exit 0
      p = parent[start]; n = 0
      while (p != "" && p + 0 > 1 && grp[p] == group && n < 64) { print p; p = parent[p]; n++ }
    }') || return 1
  tmp="$file.$$.tmp"
  printf 'holder\t%s\n' "$hpid" > "$tmp" || { rm -f "$tmp"; return 0; }
  for p in $chain; do
    identity=$(fm_pid_identity "$p" 2>/dev/null) || break
    printf '%s\t%s\n' "$p" "$identity" >> "$tmp"
  done
  mv -f "$tmp" "$file" 2>/dev/null || rm -f "$tmp"
}

# 0 while any process recorded in <run-file> is still alive under the identity it
# was recorded with, so a reused pid never keeps a finished run open.
task_shell_run_alive() {  # <run-file>
  local file=$1 pid identity
  [ -f "$file" ] || return 1
  while IFS=$'\t' read -r pid identity; do
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    [ -n "$identity" ] || continue
    [ "$(fm_pid_identity "$pid" 2>/dev/null || true)" = "$identity" ] && return 0
  done < "$file"
  return 1
}

# The three-way decision above. 0 when this window was fully handled and the
# caller must not run its ordinary triage; 1 to fall through unchanged.
# <busy-state> is the verdict the poll already read, so nothing here re-reads it.
task_shell_triage() {  # <window> <task> <busy-state> -> 0 if handled
  local win=$1 task=$2 busy_state=$3 key holder prev last class since age detail
  key=$(window_key "$win")
  [ -n "$task" ] || return 1
  # Not a positively finished turn: no claim to make in either direction. An
  # `unknown` verdict especially must not be read as a finished turn, or a lane
  # merely waiting with its agent present is exactly what gets alarmed on.
  if [ "$busy_state" != idle ]; then
    clear_task_shell_tracking "$key"
    return 1
  fi
  task_shell_holders_read
  if holder=$(crew_task_shell_running "$task" "$STATE" "$TASK_SHELL_HOLDERS"); then
    # Work in flight with nobody attached. HOLD the ladder rather than escalate
    # it: escalating ends in a relaunch that would kill a real run mid-test. The
    # escalation counter is deliberately left alone - this is not an escalation,
    # and a later genuine one must keep the history it had already earned.
    # The idle timer is deliberately left aging, unlike the write deferral's: this
    # branch preempts the ladder on every poll for as long as the run is live, and
    # keeping the timer is what lets the ladder RESUME the moment that run is gone
    # instead of granting the lane another full threshold of quiet first.
    [ -e "$STATE/.taskshell-since-$key" ] || date +%s > "$STATE/.taskshell-since-$key"
    # A hold whose run could not be read is not recorded either, so the hold and
    # the run on record always describe each other.
    task_shell_run_record "$STATE/.taskshell-run-$key" "$holder" \
      && printf '%s' "$holder" > "$STATE/.taskshell-holder-$key"
    age=$(age_of "$STATE/.taskshell-since-$key")
    resurface_absorbed "$win" "$STATE/.taskshell-resurfaced-$key" "$age" \
      "stale: $win (the worker's turn ended ${age}s ago while a run of its own is still going - $holder; held off the wedge ladder, not wedged, and not to be relaunched while that run is live; confirm the run is real progress)"
    triage_log "absorbed stale (turn ended with a task-owned run in flight, ${age}s): $win"
    return 0
  fi
  prev=$(cat "$STATE/.taskshell-holder-$key" 2>/dev/null || true)
  if [ -n "$prev" ] && task_shell_run_alive "$STATE/.taskshell-run-$key"; then
    # The hold is gone but the run that took it is not: a per-script runner or a
    # worker's loop between two holds, or queued for its next slot. Still the
    # same hold as above, on the same chain and cadence; nothing has finished.
    age=$(age_of "$STATE/.taskshell-since-$key")
    resurface_absorbed "$win" "$STATE/.taskshell-resurfaced-$key" "$age" \
      "stale: $win (the worker's turn ended ${age}s ago while a run of its own is still going - between build-slot holds, last $prev; held off the wedge ladder, not wedged, and not to be relaunched while that run is live; confirm the run is real progress)"
    triage_log "absorbed stale (turn ended with a task-owned run between build-slot holds, ${age}s): $win"
    return 0
  fi
  if [ -n "$prev" ]; then
    # It was running while the turn was over, and now it is not. This is the
    # defect itself, caught at the only moment it can be acted on cheaply: the
    # result exists and nothing is attached to collect it. Surfaced AT ONCE,
    # never on the long cadence - the whole cost of this bug is the time that
    # result spends sitting there.
    detail="stale: $win (the worker's own run has finished and its turn was already over, so nothing collected the result - was $prev; steer the worker to read its result, do not relaunch it)"
    fm_wake_append stale "$win" "$detail" || exit 1
    clear_task_shell_tracking "$key"
    wake "$detail"
    return 0
  fi
  # No run of its own, turn over. Whether the wait it declared names anything
  # checkable still matters, but that verdict does NOT belong to this function:
  # a declared wait already has an owner with an established contract
  # (handle_paused_stale's bounded cadence), and surfacing from here instead
  # replaced that contract for every ordinary pause whose subject happens to be
  # unnamed - including a dead-agent declared hold, which has its own bounded
  # recheck and must keep it. The class is annotated onto that recheck's reason
  # instead, which is where a supervisor reads a quiet declared wait anyway.
  clear_task_shell_tracking "$key"
  return 1
}

# A gone agent is not a wedge either. The wedge ladder measures a pane that is not
# moving, and it never asked whether anything is left to freeze: an agent that has
# exited never moves, its pane never churns, the idle timer never resets, and the
# escalate path below clears its own timer and re-arms it, so nothing bounded the
# count. Two lanes that had failed and lost their agent climbed past 200
# escalations each. This runs only in the branch that is about to escalate - at
# most one backend read per window per STALE_ESCALATE_SECS - and acts only on the
# two recovery-grade verdicts fm_backend_agent_state licenses, `dead` and
# `missing`; an alive, ambiguous, unreadable or unverified read keeps the ordinary
# ladder. The first such read surfaces once as a plain wake naming the gone agent
# and records its identity in .wedge-dead-<key>; every later one over the same
# identity only absorbs, restarting the timer so the read repeats at the same
# bounded cadence. The identity is the verdict plus the task's busy generation, so
# a relaunched agent that dies again is a new report, and the marker is dropped
# wherever the window's hash-scoped tracking resets (clear_stale_hash_tracking).
# Returns 0 when it handled the window, 1 when the agent is not confidently gone.
wedge_dead_agent_hold() {  # <window> <task> <since-file> <escalation-count-file> <label> <age>
  local win=$1 task=$2 since_file=$3 escalation_file=$4 label=$5 age=$6 key marker state identity gen reason
  key=$(window_key "$win")
  marker="$STATE/.wedge-dead-$key"
  state=$(fm_backend_agent_state "$(window_backend "$win")" "$win" 2>/dev/null || true)
  case "$state" in
    dead|missing) ;;
    *) rm -f "$marker"; return 1 ;;
  esac
  identity=$state
  if [ -n "$task" ] && gen=$(fm_busy_current_gen "$STATE" "$task"); then
    identity="$state:$gen"
  fi
  rm -f "$escalation_file"
  clear_write_tracking "$key"
  if [ "$(cat "$marker" 2>/dev/null || true)" = "$identity" ]; then
    date +%s > "$since_file"
    triage_log "absorbed $label (agent gone: $state, already surfaced for this agent): $win"
    return 0
  fi
  reason="stale: $win (idle ${age}s, agent gone ($state) - not a wedge; reported once, no further wedge escalation while no agent runs here)"
  fm_wake_append stale "$win" "$reason" || exit 1
  printf '%s' "$identity" > "$marker"
  rm -f "$since_file"
  triage_log_surfaced_stale "$win" "agent gone ($state)"
  wake "$reason"
}

# Repeat-poll wedge-timer bookkeeping for an already-classified stale hash
# absorbed as provably-working - repairs a missing/corrupt timer (self-heals a
# watcher restart between recording the hash and recording the timer), or
# escalates once STALE_ESCALATE_SECS have elapsed. Never re-reads the crew
# state per poll (the costly check already ran once, at classification time).
# Shared by every place a window can be timed this way: the plain non-terminal
# path, the stale_is_terminal-overridden path (a captain-relevant status-log
# line that an active run/busy pane outranked), and a busy pane past
# BUSY_TURN_MAX_SECS (busy_turn_bound_check).
# The worktree write probe and the crew's own-run activity read
# (crew_run_activity_is_recent) run ONLY here, inside the at-threshold branch
# that is about to escalate: at most one bounded read of each per window per
# STALE_ESCALATE_SECS, never per poll.
wedge_timer_check() {  # <window> <since-file> <triage-label> <escalation-count-file> <task>
  local win=$1 since_file=$2 label=$3 escalation_file=$4 task=$5 since age n reason
  since=$(cat "$since_file" 2>/dev/null || true)
  case "$since" in
    ''|*[!0-9]*)
      # Publish the repaired timer only after its old write-deferral chain is
      # gone, so observers cannot mistake a new idle window for the old chain.
      clear_write_tracking "$(window_key "$win")"
      date +%s > "$since_file"
      triage_log "absorbed $label timer reset: $win"
      ;;
    *)
      age=$(( $(date +%s) - since ))
      if [ "$age" -ge "$STALE_ESCALATE_SECS" ]; then
        if crew_worktree_written_since "$task" "$STATE" "$since_file"; then
          wedge_defer_writing "$win" "$since_file" "$label" "$age"
          return 0
        fi
        if wedge_dead_agent_hold "$win" "$task" "$since_file" "$escalation_file" "$label" "$age"; then
          return 0
        fi
        if [ -n "$task" ] && fm_backend_pane_blocked_on_axi "$(window_backend "$win")" "$win" \
          && crew_run_activity_is_recent "$task"; then
          # A worker blocked on its own validation run (a `--wait` drive call)
          # shows a quiet or long-busy pane while the run does the work. Both
          # halves are required: a live `axi run`/`axi respond` process in the
          # pane's tree (the worker is blocked on the run, not at a prompt) and
          # a run still reporting recent activity. Restart the window so the
          # next one re-reads it, and drop the escalation streak. Either half
          # missing gives no such evidence and escalates below as before.
          rm -f "$escalation_file"
          clear_write_tracking "$(window_key "$win")"
          date +%s > "$since_file"
          triage_log "absorbed $label (own validation run active with recent activity, ${age}s): $win"
          return 0
        fi
        n=$(( $(cat "$escalation_file" 2>/dev/null || echo 0) + 1 ))
        echo "$n" > "$escalation_file"
        reason="stale: $win (idle ${age}s, possible wedge, escalation $n)"
        if [ "$n" -ge "$FM_WEDGE_DEMAND_INSPECT_COUNT" ]; then
          reason="stale: $win (idle ${age}s, possible wedge, escalation $n, demand-deep-inspection: same pane has wedge-escalated $n times in a row - do not re-absorb on the run-step/pane state alone)"
        fi
        fm_wake_append stale "$win" "$reason" || exit 1
        rm -f "$since_file"
        clear_write_tracking "$(window_key "$win")"
        wake "$reason"
      fi
      ;;
  esac
}

# busy_turn_over_age: 0 iff the last completed turn or explicit native-harness
# progress is at least BUSY_TURN_MAX_SECS old. Progress is actual observed model
# or tool activity, never a timer or a busy footer. It does not emit a wake or
# change semantic busy state. Before either marker exists, age the spawn record.
# The caller checks busy state and routes a crossed bound through inspection.
busy_turn_over_age() {  # <task>
  local task=$1 f progress
  f="$STATE/$task.turn-ended"
  [ -e "$f" ] || f="$STATE/$task.meta"
  progress="$STATE/$task.progress"
  if [ -f "$progress" ] && [ "$progress" -nt "$f" ]; then f="$progress"; fi
  [ "$(age_of "$f")" -ge "$BUSY_TURN_MAX_SECS" ]
}

# Absorb a stale pane under a declared external-wait pause (paused:) or a
# dead-agent captain-held transfer, and re-surface it once every
# PAUSE_RESURFACE_SECS for a recheck so it cannot rot invisibly. Called on any
# stale poll once pause_state_class permits the bounded cadence, so it must be
# cheap: it NEVER re-reads crew state. The re-surface age is anchored on the
# status file mtime, not a per-hash marker, so a churny idle pane (a ticking
# clock, a token counter) cannot keep resetting the cadence the way a hash-tied
# timer would. The bounded re-surface itself is the shared resurface_absorbed
# above, throttled by this window's own .paused-resurfaced-<key> marker. Advances
# the stale suppressor to <hash> and flags the key paused. declared_wait_wording
# below owns how the recheck is worded.
handle_paused_stale() {  # <window> <task> <hash>
  local win=$1 task=$2 h=$3 key statusf age declaration last until now min_age
  key=$(window_key "$win")
  printf '%s' "$h" > "$STATE/.stale-$key"
  : > "$STATE/.paused-$key"
  rm -f "$STATE/.stale-since-$key" "$STATE/.wedge-escalations-$key" "$STATE/.wedge-dead-$key"
  clear_write_tracking "$key"
  statusf="$STATE/$task.status"
  now=$(date +%s)
  age=$(declared_wait_age "$statusf" "$now")
  last=$(status_declared_line "$statusf")
  min_age=$PAUSE_RESURFACE_SECS
  declaration=$(stale_wait_declaration "$task")
  if status_is_captain_held "$last" && afk_record_present; then
    triage_log "absorbed stale (captain-held, never rechecked while the away-posture record exists): $win"
    return 0
  fi
  paused_agent_gone_surface "$win" "$task" "$last" "$age" "$declaration"
  if until=$(status_paused_until "$last") \
    && [ "$now" -lt "$until" ] && [ "$age" -lt "$PAUSE_RESURFACE_SECS" ]; then
    triage_log "absorbed stale (paused until $(( until - now ))s from now, declared time not reached): $win"
    return 0
  fi
  declared_wait_wording "$last" "$age" "$now"
  if [ "$DECLARED_WAIT_DUE" = 1 ]; then
    # The declared time has passed: recheck now, once per declaration, then
    # hold the cadence.
    declaration="$declaration:due"
    min_age=0
  fi
  resurface_absorbed "$win" "$STATE/.paused-resurfaced-$key" "$age" "stale: $win ($DECLARED_WAIT_REASON)" "$declaration" "$min_age"
  triage_log "absorbed stale ($DECLARED_WAIT_DETAIL, age ${age}s): $win"
}

# A worker's own `paused:` wait whose agent has exited cannot clear: the agent
# that declared it was the only thing that would ever collect the result or say
# the wait is over, and a background job it launched usually died with it. The
# bounded cadence above is right for a wait that is still being waited on, and
# wrong for this one - on 2026-09-24 a worker declared a background measurement
# and exited, and the lane sat dead for four hours until the recheck. So the
# first sight of that pairing surfaces once, promptly, as a gone agent, and every
# later sight of the same agent takes the ordinary cadence, throttled from this
# surface. The identity is the busy generation, as in wedge_dead_agent_hold, so a
# relaunched agent that exits again reports again; the marker is dropped only when the
# declaration ends (clear_pause_state), so pane churn inside it cannot re-report.
# Only a worker-declared `paused:` on an ordinary crew qualifies. An exited agent
# is expected, and stays on the cadence, for a captain-held transfer (the captain
# owns that wait), a secondmate (whose liveness is never read), and a task whose
# agent firstmate stopped on purpose (state/<id>.agent-stopped, which
# stopped_agent_hold hands to this cadence while a wait is declared).
# The liveness read happens only when pause_state_class's own dead-agent recheck
# admitted the window (a timestamp, not its `working` confirmation) and this
# agent has not been reported yet, so a reported pane, or a live one whose recheck
# pause_state_class already dropped, costs no extra read.
# Wakes (and exits the cycle) when it surfaces; otherwise returns.
paused_agent_gone_surface() {  # <window> <task> <declared-line> <age> <declaration>
  local win=$1 task=$2 last=$3 age=$4 declaration=$5 key marker recheck identity gen state reason
  status_is_paused "$last" || return 0
  [ "$(window_kind "$win")" != secondmate ] || return 0
  [ -L "$STATE/$task.agent-stopped" ] || [ ! -f "$STATE/$task.agent-stopped" ] || return 0
  key=$(window_key "$win")
  recheck="$STATE/.paused-rechecked-$key"
  [ -f "$recheck" ] && [ "$(cat "$recheck" 2>/dev/null || true)" != working ] || return 0
  marker="$STATE/.paused-agent-gone-$key"
  identity=gone
  if gen=$(fm_busy_current_gen "$STATE" "$task"); then identity="gone:$gen"; fi
  [ "$(cat "$marker" 2>/dev/null || true)" != "$identity" ] || return 0
  state=$(fm_backend_agent_state "$(window_backend "$win")" "$win" 2>/dev/null || true)
  case "$state" in dead|missing) ;; *) return 0 ;; esac
  reason="stale: $win (paused ${age}s, agent gone ($state) - its declared wait cannot clear with no agent left to finish it; reported once for this agent, then rechecked on the long pause cadence; relaunch the worker or take over the wait)"
  fm_wake_append stale "$win" "$reason" || exit 1
  printf '%s' "$identity" > "$marker"
  printf '%s' "$declaration" > "$STATE/.paused-resurfaced-$key"
  triage_log_surfaced_stale "$win" "declared pause, agent gone ($state)"
  wake "$reason"
}

# Seconds since <status-file> last changed, the age every declared-wait reason
# reports; a missing or unreadable mtime reads as just now.
declared_wait_age() {  # <status-file> <now>
  local mtime
  mtime=$(stat_mtime "$1")
  case "$mtime" in ''|*[!0-9]*) mtime=$2 ;; esac
  printf '%s' "$(( $2 - mtime ))"
}

# How a stale wake words a declared wait, and the ONE place that is written.
# Both paths that surface one use it - handle_paused_stale's bounded recheck,
# and surface_nonterminal_stale's first sight of a wait whose agent is not
# confirmed stopped - so a declared wait reads as the wait it is whichever path
# saw the quiet pane first. The first-sight path used to print a bare `stale:
# <window>`, which reads as a possible wedge: on 2026-09-20 and 2026-09-21 one
# fleet produced both verdicts for the same declared shape.
#
# The recheck names WHICH human the declared wait is on, because that is the
# whole point of a recheck the captain reads: an external dependency for
# paused:, and the captain themself for a verified hold. Only the captain-held
# verb takes the second wording; a caller that reached the bounded cadence off
# pause tracking alone, with no declaring verb left on the log, keeps the
# external-wait wording it always had.
#
# Sets DECLARED_WAIT_REASON, DECLARED_WAIT_DETAIL for the triage log, and
# DECLARED_WAIT_DUE (1 when a declared clearing time has passed). A time that
# has not come yet is worded as beyond the recheck cadence, because both callers
# absorb a not-yet-due time until that cadence is spent.
DECLARED_WAIT_REASON=
DECLARED_WAIT_DETAIL=
DECLARED_WAIT_DUE=0

declared_wait_wording() {  # <declared-line> <age-secs> <now>
  local last=$1 age=$2 now=$3 until
  DECLARED_WAIT_DUE=0
  if status_is_captain_held "$last"; then
    DECLARED_WAIT_DETAIL="captain-held, awaiting the captain"
    DECLARED_WAIT_REASON="captain-held ${age}s, awaiting the captain - verified hold transfer, rechecked on a long cadence not a wedge; answer the held decision or release the hold"
    return 0
  fi
  if until=$(status_paused_until "$last") && [ "$now" -lt "$until" ]; then
    DECLARED_WAIT_DETAIL="paused, declared time beyond recheck cadence"
    DECLARED_WAIT_REASON="paused ${age}s, awaiting external - the declared time is beyond the recheck cadence; confirm the wait still holds"
  elif [ -n "${until:-}" ]; then
    DECLARED_WAIT_DETAIL="paused, declared time reached"
    DECLARED_WAIT_REASON="paused ${age}s, awaiting external - the declared clearing time has passed, rechecked on a long cadence not a wedge; confirm the wait cleared"
    DECLARED_WAIT_DUE=1
  else
    DECLARED_WAIT_DETAIL="paused, awaiting external"
    DECLARED_WAIT_REASON="paused ${age}s, awaiting external - declared pause, rechecked on a long cadence not a wedge; confirm the wait still holds"
  fi
  # Whether this wait names something a supervisor can resolve is the difference
  # between a recheck worth trusting and one that reads a dead job as a fact:
  # firstmate took `paused: waiting on background test run bhymd1si9` at face
  # value on 2026-09-22 and instructed the worker to let that job finish, when
  # nothing it could run answered whether the job still existed. Only the
  # unverifiable case is annotated, so a wait naming a pid, a build-slot holder,
  # a run id, a URL, a path or a clearing time reads exactly as it always has,
  # and a captain-held transfer is never annotated because the subject of that
  # wait is the captain rather than a job (status_wait_subject_class in
  # bin/fm-classify-lib.sh owns the classification).
  if [ "$(status_wait_subject_class "$last" 2>/dev/null || true)" = unverifiable ]; then
    DECLARED_WAIT_REASON="$DECLARED_WAIT_REASON. This wait names nothing this supervisor can check, so it is not evidence the work still exists: ask what it is on rather than instructing it to keep waiting"
  fi
}

# A bare turn-end while the worker's latest word is a declared `paused:` wait.
# A worker riding a monitor ends a short turn about once a minute, and each
# turn-end used to surface as a signal with nothing new to read: 2026-09-23, a
# flaky-test worker that declared `paused: before/after measurement running`
# raised about ten in a row overnight, each costing a handling turn. The
# declaration already tells the supervisor the worker is idle on purpose, so
# the turn-end is absorbed the way the same wait's stale pane is, on the same
# bounded cadence (a `paused:` line's own `until` time, else
# PAUSE_RESURFACE_SECS measured from the declaration), so a forgotten wait is
# still rechecked. Its own throttle marker, .paused-turnend-resurfaced-<task>,
# holds the declaration that last surfaced, because the stale path's marker is
# keyed by window and a churning pane is never stale.
#
# Only a batch made ENTIRELY of turn-end markers is eligible. A status append
# in the batch is new worker word - and one that is captain-relevant is
# classified before this is asked - and a latest line that is anything but the
# unresolved pause (a `working:` resume, `done:`, `blocked:`) is not a declared
# wait at all, so both take the ordinary triage. Nothing here reads crew state
# or a pane, so a quiet pane with no declared wait keeps the wedge path.
# Returns 0 to absorb, 1 when this is not that case, and 2 when the declared
# wait is due its recheck and must surface whatever the crew's evidence says.
# A due recheck records the throttle marker, so the caller must surface it.
signal_declared_pause_disposition() {  # <file> ...
  local f base task statusf last declaration now age until marker scope due=0 file_due
  local -a due_tasks=() due_scopes=()
  [ "$#" -gt 0 ] || return 1
  now=$(date +%s)
  for f in "$@"; do
    base=${f##*/}
    case "$base" in *.turn-ended) task=${base%.turn-ended} ;; *) return 1 ;; esac
    [ -n "$task" ] || return 1
    statusf="$STATE/$task.status"
    last=$(status_declared_line "$statusf")
    status_is_paused "$last" || return 1
    declaration=$(stale_wait_declaration "$task")
    age=$(declared_wait_age "$statusf" "$now")
    marker="$STATE/.paused-turnend-resurfaced-$task"
    scope=$declaration
    file_due=0
    if until=$(status_paused_until "$last") && [ "$now" -ge "$until" ]; then
      scope="$declaration:due"
      [ "$(cat "$marker" 2>/dev/null || true)" = "$scope" ] || file_due=1
    fi
    if [ "$file_due" = 0 ] && [ "$age" -ge "$PAUSE_RESURFACE_SECS" ]; then
      if [ ! -e "$marker" ] || [ "$(cat "$marker" 2>/dev/null || true)" != "$scope" ] \
        || [ "$(age_of "$marker")" -ge "$PAUSE_RESURFACE_SECS" ]; then
        file_due=1
      fi
    fi
    if [ "$file_due" = 1 ]; then
      due=1
      due_tasks+=("$task")
      due_scopes+=("$scope")
    fi
  done
  if [ "$due" = 1 ]; then
    local i
    for ((i = 0; i < ${#due_tasks[@]}; i++)); do
      printf '%s' "${due_scopes[$i]}" > "$STATE/.paused-turnend-resurfaced-${due_tasks[$i]}"
    done
    return 2
  fi
  triage_log "absorbed turn-end under a declared pause: $*"
  return 0
}

# Apply the busy-pane completed-turn bound to a window whose bound has already
# crossed, honoring the worker's OWN declared external wait. Prints/queues
# nothing itself; it only chooses which absorber owns the crossed bound.
# 0 when the declared-pause cadence took the pane, 1 when the wedge timer did.
#
# A busy pane past BUSY_TURN_MAX_SECS is normally a wedge suspect because a hung
# foreground call can hide behind a busy signature. A `paused:` declaration or
# verified captain-held transfer instead identifies that live foreground call as
# the expected external wait. The caller has already confirmed liveness through
# the busy verdict, so this exception does not suppress undeclared wedges or
# alter the separate non-busy classification. handle_paused_stale keeps the
# exception bounded by re-surfacing it once per PAUSE_RESURFACE_SECS. Away mode
# remains daemon-owned and receives the undecorated wake identity for its own
# classification, which is why the declaration is read before the afk branch
# rather than after it.
busy_turn_bound_check() {  # <window> <task> <hash> <since-file> <escalation-file>
  local win=$1 task=$2 h=$3 since_file=$4 escalation_file=$5 key statusf declared
  statusf="$STATE/$task.status"
  if status_is_paused_or_captain_held "$(status_declared_line "$statusf")"; then
    if afk_present; then
      # Away mode is daemon-owned, so this bound hands off the PLAIN wake identity
      # and lets the daemon classify the declaration itself - the undecorated
      # identity the rest of this function's contract promises. Running the wedge
      # timer here instead would decorate the wake as a possible wedge, and that
      # decoration overrides the daemon's own pause verdict for the pane: the
      # ladder then climbs on every re-arm, escalating a crew that declared the
      # wait itself once per FM_STALE_ESCALATE_SECS for as long as the wait lasts.
      # The one-shot is keyed on the DECLARATION (stale_wait_declaration),
      # never on the pane hash: a busy pane's harness footer ticks on every
      # capture, so a hash-keyed one-shot would re-fire on every poll and the
      # daemon, which relaunches the watcher after each handled wake, would be
      # woken in a loop for the whole declared wait. The suppressor therefore
      # advances to the declaration rather than the hash, and the daemon is woken
      # once per distinct declaration. The wedge timer, escalation count and
      # write-deferral chain are cleared exactly as handle_paused_stale clears
      # them, so an undeclared busy phase that had already started the timer does
      # not resume its count the moment the declaration is lifted. Normal-mode
      # pause tracking stays unwritten here, exactly as the idle away-mode handoff
      # leaves it, because the daemon owns that bookkeeping.
      key=$(window_key "$win")
      rm -f "$since_file" "$escalation_file"
      clear_write_tracking "$key"
      clear_task_shell_tracking "$key"
      declared=$(stale_wait_declaration "$task")
      if captain_held_silenced "$(status_declared_line "$statusf")"; then
        printf '%s' "$declared" > "$STATE/.stale-$key"
        triage_log "absorbed busy over-age pane (captain-held, never rechecked while the away-posture record exists): $win"
        return 0
      fi
      if [ "$(cat "$STATE/.stale-$key" 2>/dev/null || true)" != "$declared" ]; then
        fm_wake_append stale "$win" "stale: $win" || exit 1
        printf '%s' "$declared" > "$STATE/.stale-$key"
        wake "stale: $win"
      fi
      return 0
    fi
    handle_paused_stale "$win" "$task" "$h"
    return 0
  fi
  wedge_timer_check "$win" "$since_file" "busy (no completed turn)" "$escalation_file" "$task"
  return 1
}

clear_pause_state() {  # <window-key>
  local key=$1
  rm -f "$STATE/.paused-$key" "$STATE/.paused-rechecked-$key" "$STATE/.paused-resurfaced-$key" "$STATE/.paused-agent-gone-$key"
}

# The hash-scoped half of clear_pause_tracking: the stale suppressor, its wedge
# timer and escalation count, and the write-deferral chain. Split out so a caller
# that must keep a window's DECLARATION-scoped pause state - its .paused-* flag,
# recheck, and re-surface throttle - can still reset the per-hash half alone.
clear_stale_hash_tracking() {  # <window-key>
  local key=$1
  clear_write_tracking "$key"
  clear_task_shell_tracking "$key"
  rm -f "$STATE/.stale-$key" "$STATE/.stale-since-$key" "$STATE/.wedge-escalations-$key" "$STATE/.wedge-dead-$key"
}

clear_pause_tracking() {  # <window-key>
  local key=$1
  clear_pause_state "$key"
  clear_stale_hash_tracking "$key"
}

# Reconcile a declared pause or captain-held status with authoritative crew state.
# After fm-crew-state has fallen back to stopped or unknown, paused classification is
# recovered only for a confidently dead ordinary crew, or for a secondmate, whose
# endpoint liveness this function deliberately never reads.
# The declaration is the crew's status_declared_line, as everywhere on the stale
# path, so a resolution appended after a declared wait does not erase that wait
# (bin/fm-classify-lib.sh owns why).
#
# A THIRD case is recovered the opposite way: crew_absorb_class's `working` verdict
# for a running/fixing/ci no-mistakes run (source: run-step) is not automatically
# new undeclared work. A crew's own no-mistakes round is one of the bounded waits
# `paused:` exists to name (bin/fm-brief.sh's own worker-facing examples list it),
# so while the declared pause is still the crew's current declaration (the gate
# above already confirmed no newer event replaced it) and its agent is confirmed alive,
# a `working` verdict CONFIRMS the declared wait rather than contradicting it -
# printed as `paused` so the caller takes the long PAUSE_RESURFACE_SECS cadence
# instead of arming the short wedge timer on a pane that is idle by design (the
# 2026-09-15 fix-round incident: three benign flavors of this, all wedge-escalated
# every ~4 minutes). This is NOT a free pass: a dead agent still falls through to
# the ordinary `working` return below so the existing short wedge cadence keeps
# catching a worker that died mid-round, and the confirmation itself is re-verified
# against fresh crew state every STALE_ESCALATE_SECS (recheck_file's `working`
# content below, distinct from the dead-agent recheck's timestamp-only content, so
# the fast path can tell which reconciliation is cached without re-reading crew
# state or agent liveness on every poll). The bounding ceiling past that is
# handle_paused_stale's own re-surface: once the round's own step transitions off
# working (done/failed/parked), the next classification no longer reaches this
# branch, and independently the declared pause still re-surfaces once every
# PAUSE_RESURFACE_SECS for a recheck even if the run never stops reporting
# working - the same ceiling every other declared pause already gets, not a new
# unbounded one.
pause_state_class() {  # <window> <task>
  local win=$1 task=$2 key last recheck_file class agent_alive kind mode
  key=$(window_key "$win")
  last=$(status_declared_line "$STATE/$task.status")
  recheck_file="$STATE/.paused-rechecked-$key"
  if ! status_is_paused_or_captain_held "$last"; then
    rm -f "$recheck_file"
    crew_absorb_class "$task"
    return
  fi
  # Read once past the declared-wait gate and reused by both liveness gates below,
  # so a mate's stale poll costs one metadata scan rather than one per gate, and the
  # far more common no-declaration path above still costs none.
  kind=$(window_kind "$win")
  if [ -e "$STATE/.paused-$key" ] && [ "$(age_of "$recheck_file")" -lt "$STALE_ESCALATE_SECS" ]; then
    mode=$(cat "$recheck_file" 2>/dev/null || true)
    if [ "$mode" = working ]; then
      # Cached run-step confirmation still fresh: no agent-liveness read needed,
      # a dead agent would have been caught the last time this was verified and
      # will be caught again once the cache goes stale.
      printf 'paused'
      return
    fi
    if [ "$kind" != secondmate ]; then
      agent_alive=$(fm_backend_agent_alive "$(window_backend "$win")" "$win" 2>/dev/null) || agent_alive=unknown
      if [ "$agent_alive" != dead ]; then
        rm -f "$recheck_file"
        printf 'none'
        return
      fi
    fi
    printf 'paused'
    return
  fi
  class=$(crew_absorb_class "$task")
  if [ "$class" = working ]; then
    if [ "$kind" != secondmate ]; then
      agent_alive=$(fm_backend_agent_alive "$(window_backend "$win")" "$win" 2>/dev/null) || agent_alive=unknown
      if [ "$agent_alive" != dead ]; then
        printf 'working' > "$recheck_file"
        printf 'paused'
        return
      fi
    fi
    rm -f "$recheck_file"
    printf 'working'
    return
  fi
  if [ "$kind" != secondmate ]; then
    agent_alive=$(fm_backend_agent_alive "$(window_backend "$win")" "$win" 2>/dev/null) || agent_alive=unknown
    if [ "$agent_alive" != dead ]; then
      rm -f "$recheck_file"
      printf 'none'
      return
    fi
  fi
  # Recover paused classification for a declared wait that authoritative crew state
  # could not name. Reaching here already proves the only two admissible cases: an
  # ordinary crew whose agent the gate above confirmed dead, so no live decision gate
  # is being silenced, or a secondmate, whose endpoint liveness is deliberately never
  # read and so cannot supply that confirmation. Without the mate case a mate's
  # status-declared `captain-held` transfer - which has no current-state mapping
  # and so arrives as `none` - would be silenced by every caller rather than taking
  # the bounded re-surface cadence, and a forgotten declaration would rot invisibly.
  [ "$class" = none ] && class=paused
  case "$class" in
    paused) date +%s > "$recheck_file" ;;
    *) rm -f "$recheck_file" ;;
  esac
  printf '%s' "$class"
}

# The two records of one ordinary crew wait, and why its stale alarm reads both.
#
# status_is_paused_or_captain_held reads the status LINE a worker wrote, which is
# the only record when the worker itself is waiting. It is not the only record
# there is: once firstmate hands work to the captain, the wait is written into the
# BACKLOG by bin/fm-captain-hold.sh, and the worker's last line stays whatever it
# was - routinely `done: PR ...` after a delivery, which no line predicate can
# read as a wait. An alarm bounded only by the line therefore re-fires for the
# captain's whole thinking time, on exactly the work they already have in hand.
#
# `open` is that record's own read-only predicate and owns its semantics: exit 0
# still an open captain call, 1 not, 2 could not be established. Only a 0 bounds
# an alarm here, so an unreadable backlog, an incompatible or absent tasks-axi,
# and a row this home does not carry all keep alarming exactly as they do today -
# a wait this watcher cannot prove is not a wait.
#
# The read costs one subprocess and runs only where the watcher is about to
# alarm, so at most once per distinct stale hash per window, beside the crew-state
# read the same paths already pay. The secondmate stale gate deliberately runs
# before this bound and admits only status-declared waits: a backlog-only hold
# whose mate still says `working:` or `done:` does not reach this read. Reaching
# it would put backlog reads into windows deliberately skipped on ordinary polls.
STALE_WAIT_DECLARATION=

CAPTAIN_CALL_IDENTITY=

task_captain_call_open() {  # <task>
  local task=$1
  CAPTAIN_CALL_IDENTITY=
  [ -n "$task" ] || return 1
  CAPTAIN_CALL_IDENTITY=$(FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-captain-hold.sh" \
    open "$task" --identity 2>/dev/null) || return 1
  return 0
}

# The identity a declared wait's re-surface throttle is bound to: the worker's
# declaration itself, which bin/fm-classify-lib.sh's status_declared_identity
# owns. A new declaration - a replacement wait, a fresh delivery, a blocker -
# changes it and so starts its own window instead of inheriting the silence of
# the one before it, while the lines that declare nothing (a resolution, a note,
# the build lock's own queue wait, and only that) leave the window alone. Bound
# to the whole log's signature until 2026-09-23, every one of those lines
# re-surfaced a wait already surfaced inside its cadence.
stale_wait_declaration() {  # <task>
  printf 'declared:%s' "$(status_declared_identity "$STATE/$1.status")"
}

# The same scope for a captain call, carrying the CALL's own lifecycle identity
# beside the status signature. The status log is not enough on its own: a task
# can be answered with `--release` and held again as a genuinely different call
# without any status append, and binding the throttle to the signature alone let
# the second call inherit the first one's silence and absorbed its first sight.
# That first sight is the one alarm this bound must never swallow - a decision
# waiting on the captain that is never surfaced is invisible, where a delivery
# announced twice is merely noise.
captain_call_declaration() {  # <task> <call-identity>
  printf 'captain-hold:%s:%s' "$2" "$(fm_wake_signal_sig "$STATE/$1.status" || true)"
}

# 0 when <declaration> has already been alarmed for this window inside the
# current PAUSE_RESURFACE_SECS. A pure read: recording an alarm is the caller's,
# so the throttle is never advanced by a sighting it just absorbed.
stale_wait_throttled() {  # <window-key> <declaration>
  local throttle="$STATE/.paused-resurfaced-$1"
  [ "$(cat "$throttle" 2>/dev/null || true)" = "$2" ] \
    && [ "$(age_of "$throttle")" -lt "$PAUSE_RESURFACE_SECS" ]
}

# The same bound, for a stale window whose last line IS captain-relevant. That
# line is real and its first sight must still reach the captain, but a delivery
# they are already holding has nothing new to say on the next pane tick.
# Sets STALE_WAIT_DECLARATION to the scope this sighting is bound to, and leaves
# it EMPTY when no open captain call bounds it, so an unheld delivery, a blocker,
# and a failure alarm exactly as they do today.
# Returns 0 to absorb this sighting; 1 to alarm, after which the caller records
# the throttle through stale_wait_record once its own wake append has succeeded.
# Record a fired wake against the bounded cadence, and ONLY after that wake was
# durably appended. A marker written ahead of the append outlives a failed one:
# the watcher exits with no wake queued, and the next sighting reads the fresh
# marker and absorbs the retry, which is the single way this bound could swallow
# an alarm outright rather than delay it.
stale_wait_record() {  # <window-key>
  [ -n "$STALE_WAIT_DECLARATION" ] || return 0
  printf '%s' "$STALE_WAIT_DECLARATION" > "$STATE/.paused-resurfaced-$1"
}

# Bound a due stale alarm for an ordinary crew task held for the captain.
# Backlog-only secondmate holds are outside this guard because the earlier gate
# preserves their no-backlog-read hot path.
# While the away-posture record exists the bound is absolute: an open captain
# call is never rechecked, whatever the throttle says, because nobody is there
# to answer it and the return brief lists it.
captain_call_stale_bound() {  # <window-key> <task>
  local key=$1 task=$2
  STALE_WAIT_DECLARATION=
  task_captain_call_open "$task" || return 1
  STALE_WAIT_DECLARATION=$(captain_call_declaration "$task" "$CAPTAIN_CALL_IDENTITY")
  afk_record_present && return 0
  stale_wait_throttled "$key" "$STALE_WAIT_DECLARATION"
}

# The evidence trail for a stale wake that FIRES. triage_log has always recorded
# only what the watcher absorbs, so a surfaced wake left no line and the log read
# as if nothing had happened; that gap cost a full investigation on 2026-09-21,
# when a task whose landing was blocked by a healthy validated PR head alarmed
# with a bare "stale: <window>" and no trace of why. This names the landing
# class the owner answered, which is the fact that decided the alarm.
triage_log_surfaced_stale() {  # <window> <path>
  local win=$1 how=$2 task
  task=$(window_to_task "$win" "$STATE")
  fm_awaiting_landing_read "$task" "$STATE"
  triage_log "surfaced stale ($how; landing=${FM_AWAITING_LANDING_CLASS:-none}${FM_AWAITING_LANDING_DETAIL:+ - $FM_AWAITING_LANDING_DETAIL}): $win"
}

# A deliberately stopped agent is not a wedge. bin/fm-control.sh `exit` records
# state/<id>.agent-stopped, and a pane holding only a shell over that record has
# nothing left to freeze: repeating the wedge ladder at it (idle, escalation 1, 2,
# 3, then demand-deep-inspection) measures an agent that was taken away on purpose.
# The awaiting-landing owner already quiets a stopped task whose work reported
# done. This covers the rest - work stopped with edits unlanded and no PR, for
# example a cancelled card whose local copy waits for the word to discard it -
# which needs firstmate exactly once, to decide between discarding and relaunching.
# So the first stable idle pane over a given stop record surfaces as one plain
# wake naming that decision, its identity is recorded in .stale-stopped-<key>, and
# every later poll over the same record only absorbs. Returns 0 when it handled
# the window (the caller skips the rest of stale triage), 1 when the task has no
# stop record, holds a declared wait, or the landing owner has a class for it. A relaunch removes the record (bin/fm-spawn.sh)
# and the identity with it, so the next stop surfaces afresh.
stopped_agent_hold() {  # <window> <task> <window-key> <hash>
  local win=$1 task=$2 key=$3 h=$4 marker="$STATE/$2.agent-stopped" mark identity reason
  mark="$STATE/.stale-stopped-$key"
  if [ -z "$task" ] || [ -L "$marker" ] || [ ! -f "$marker" ]; then
    rm -f "$mark"
    return 1
  fi
  # A declared wait keeps its own bounded re-surface cadence: its recheck is the
  # only thing that ever brings that wait back to firstmate.
  ! status_is_paused_or_captain_held "$(status_declared_line "$STATE/$task.status")" || return 1
  # The awaiting-landing owner keeps its own answers: a stopped task it calls
  # awaiting landing never reaches here, and one it calls landing-blocked must
  # keep alarming with its landing detail.
  [ "$(fm_awaiting_landing_class "$task" "$STATE")" = none ] || return 1
  identity=$(cat "$marker" 2>/dev/null) || identity=
  [ -n "$identity" ] || identity=stopped
  # Whatever position the ladder held for this window is dropped: the quiet that
  # follows a deliberate stop is not time toward a wedge.
  clear_pause_tracking "$key"
  if [ "$(cat "$mark" 2>/dev/null || true)" = "$identity" ]; then
    triage_log "absorbed stale (agent stopped deliberately, already surfaced for this stop): $win"
    return 0
  fi
  reason="stale: $win (agent stopped deliberately and its work is not landed - not a wedge; waiting on a decision to discard the local copy or relaunch the agent)"
  fm_wake_append stale "$win" "$reason" || exit 1
  triage_log_surfaced_stale "$win" "agent stopped deliberately"
  printf '%s' "$identity" > "$mark"
  wake "$reason"
}

# Surface a stale pane no classifier could resolve, so firstmate inspects it: it
# may have finished through an interactive menu that wrote no status, be waiting on
# a decision, or be wedged. pause_state_class deliberately answers `none` for a
# still-LIVE agent even under a declared wait, so a worker genuinely waiting on a
# decision is never silenced - which routes every parked-but-live worker here, on
# first sight of each distinct stale hash.
#
# So a legitimate wait bounds this path to the same once-per-PAUSE_RESURFACE_SECS
# cadence resurface_absorbed owns for the absorbed paths, throttled by this
# window's own .paused-resurfaced-<key> marker: an idle parked pane still churns
# its hash (a clock, a token counter), and each new hash re-enters this path, so
# without that bound one wait re-alarms firstmate for its whole duration.
# The FIRST sight still wakes, keeping the inspect-an-inconclusive-state intent,
# and the throttle is read BEFORE anything is queued and advanced only by a wake
# that really fires - a throttle written by the wake it should have prevented, or
# read after that wake was already appended, bounds nothing.
# Both records of an ordinary crew wait bound it (see task_captain_call_open
# above): the status line the worker declared, and the backlog hold firstmate
# recorded once the captain took the work in hand.
surface_nonterminal_stale() {  # <window> <hash>
  local win=$1 h=$2 key task last declared=1 bounded=1 throttled=1 until now reason
  key=$(window_key "$win")
  task=$(window_to_task "$win" "$STATE")
  last=$(status_declared_line "$STATE/$task.status")
  STALE_WAIT_DECLARATION=
  if status_is_paused "$last"; then
    declared=0
    bounded=0
    STALE_WAIT_DECLARATION=$(stale_wait_declaration "$task")
    if until=$(status_paused_until "$last"); then
      now=$(date +%s)
      if [ "$now" -lt "$until" ]; then
        throttled=0
      else
        STALE_WAIT_DECLARATION="$STALE_WAIT_DECLARATION:due"
        stale_wait_throttled "$key" "$STALE_WAIT_DECLARATION" && throttled=0
      fi
    else
      stale_wait_throttled "$key" "$STALE_WAIT_DECLARATION" && throttled=0
    fi
  elif status_is_captain_held "$last"; then
    declared=0
    bounded=0
    STALE_WAIT_DECLARATION=$(stale_wait_declaration "$task")
    if captain_held_silenced "$last"; then
      throttled=0
    else
      stale_wait_throttled "$key" "$STALE_WAIT_DECLARATION" && throttled=0
    fi
  elif captain_call_stale_bound "$key" "$task"; then
    bounded=0
    throttled=0
  elif [ -n "$STALE_WAIT_DECLARATION" ]; then
    bounded=0
  fi
  reason="stale: $win"
  if [ "$declared" -eq 0 ] && [ "$throttled" -ne 0 ]; then
    # A declared wait whose agent is not confirmed stopped still surfaces at its
    # first sight - pause_state_class owns why a live agent does not take the
    # bounded cadence outright - but as the declared wait it is, never bare.
    now=$(date +%s)
    declared_wait_wording "$last" "$(declared_wait_age "$STATE/$task.status" "$now")" "$now"
    reason="stale: $win ($DECLARED_WAIT_REASON; first seen quiet with its agent not confirmed stopped, so check it is on that wait rather than held at a prompt)"
  fi
  if [ "$throttled" -ne 0 ]; then
    fm_wake_append stale "$win" "$reason" || exit 1
    triage_log_surfaced_stale "$win" "non-terminal"
    stale_wait_record "$key"
  fi
  printf '%s' "$h" > "$STATE/.stale-$key"
  rm -f "$STATE/.stale-since-$key"
  clear_write_tracking "$key"
  if [ "$declared" -eq 0 ]; then
    : > "$STATE/.paused-$key"
    date +%s > "$STATE/.paused-rechecked-$key"
  elif [ "$bounded" -eq 0 ]; then
    # A backlog hold is NOT a declared pause, and must not be dressed up as one:
    # the loop-top reconciliation and pause_state_class both read the status LINE,
    # so a .paused-* flag this line does not support would be cleared on the next
    # poll - taking the throttle with it - and would hand the mate and dead-agent
    # cadences a declaration they were never given. Only the shared re-surface
    # marker is kept, which is the whole of what this bound needs.
    rm -f "$STATE/.paused-$key" "$STATE/.paused-rechecked-$key"
  else
    clear_pause_state "$key"
  fi
  if [ "$throttled" -eq 0 ]; then
    triage_log "absorbed non-terminal stale (declared wait or open captain call already re-surfaced this window): $win"
    return 0
  fi
  wake "$reason"
}

# Check and heartbeat cadence must survive actionable exits and restarts: the
# watcher may be relaunched before in-memory counters reach their threshold on a
# busy fleet. Persist the schedule as file mtimes instead.
age_of() {  # seconds since file mtime; "due immediately" if missing
  local f=$1 m now
  m=$(stat_mtime "$f") || { echo 999999; return; }
  now=$(date +%s)
  [ "$m" -le "$now" ] || { echo 999999; return; }
  echo $(( now - m ))
}

# Layer 2 + 3 signal scan: status files and turn-end markers.
# Each file is compared against its persisted reported signature in .seen-* rather
# than mtime-vs-a-startup-touch, so signals that land while no watcher is running
# are caught by the next one and same-second writes cannot slip through a strict
# -nt comparison.
# Status signatures include observable file and readability state, while turn-end
# markers retain their size-and-mtime signature.
# Pure read: prints one "<seen-file>\t<sig>\t<file>" line per changed file.
# The caller records reported state only after surfacing or intentional absorption,
# and commits a status classification position only after a successful span read.
scan_signals() {
  local f sig sf
  for f in "$STATE"/*.status "$STATE"/*.turn-ended; do
    if [ ! -e "$f" ]; then
      case "$f" in *.status) [ -L "$f" ] || continue ;; *) continue ;; esac
    fi
    sig=$(fm_wake_signal_sig "$f") || continue
    [ -n "$sig" ] || continue
    sf=$(fm_wake_signal_seen_path "$STATE" "$f")
    case "$f" in
      *.status) fm_wake_signal_seen_current "$STATE" "$f" && continue ;;
      *) [ "$sig" = "$(cat "$sf" 2>/dev/null)" ] && continue ;;
    esac
    printf '%s\t%s\t%s\n' "$sf" "$sig" "$f"
  done
  return 0
}

# Deliver a durably queued process-event result to firstmate. Publication is
# owned by bin/fm-procevent.sh - by the runner at capture time and by reconcile's
# re-announcement - so this decides only whether a queued check record has been
# surfaced yet, then reports it through the same actionable exit every other wake
# uses. Without it a captured result sits on the queue until something else
# happens to wake firstmate, which is exactly the missed delivery this repairs.
# Dedup uses the same .seen-* discipline as scan_signals: the durable record is
# always written before its marker, so nothing is suppressed before it is queued,
# and re-announcement, drain-time deduplication, and the handled acknowledgement
# keep their existing owners untouched.
procevent_surfaced_marker() {  # <queue-key>
  printf '%s/.seen-procevent-%s' "$STATE" "$(printf '%s' "$1" | LC_ALL=C od -An -tx1 | tr -d ' \n')"
}

procevent_surface_after_output() {
  local output_status=$1 key marker tmp status=0
  if [ "$output_status" -eq 0 ]; then
    for key in $PROCEVENT_SURFACED; do
      marker=$(procevent_surfaced_marker "$key")
      tmp=$(umask 077; mktemp "$STATE/.seen-procevent.XXXXXX") || { status=1; continue; }
      if ! mv -f -- "$tmp" "$marker"; then
        rm -f -- "$tmp"
        status=1
      fi
    done
  fi
  fm_lock_release "$FM_WAKE_QUEUE_LOCK"
  return "$status"
}

procevent_surface_queued() {
  local key reason captured="" stranded="" unstarted=""
  PROCEVENT_SURFACED=
  [ -s "$FM_WAKE_QUEUE" ] || return 0
  fm_lock_acquire_wait "$FM_WAKE_QUEUE_LOCK"
  while IFS= read -r key; do
    case "$key" in procevent:*) ;; *) continue ;; esac
    [ -e "$(procevent_surfaced_marker "$key")" ] && continue
    PROCEVENT_SURFACED="$PROCEVENT_SURFACED $key"
    # A stranded source or one whose launch never proved itself is the opposite
    # of a captured result: nothing is collecting for it. Headlining either as
    # a capture would present it as healthy, which is the shape of defect
    # these wakes exist to surface.
    case "$key" in
      procevent:*:stranded:*) stranded="$stranded $key" ;;
      procevent:*:launch-failed:*) unstarted="$unstarted $key" ;;
      *) captured="$captured $key" ;;
    esac
  done < <(fm_wake_queued_keys_locked check)
  if [ -z "$PROCEVENT_SURFACED" ]; then
    fm_lock_release "$FM_WAKE_QUEUE_LOCK"
    return 0
  fi
  reason="check:"
  [ -z "$captured" ] || reason="$reason process-event result captured:$captured"
  if [ -n "$stranded" ]; then
    [ "$reason" = "check:" ] || reason="$reason;"
    reason="$reason process-event source stranded:$stranded"
  fi
  if [ -n "$unstarted" ]; then
    [ "$reason" = "check:" ] || reason="$reason;"
    reason="$reason process-event source failed to start:$unstarted"
  fi
  # shellcheck disable=SC2034 # Consumed by wake() in the separately linted transition owner.
  FM_WAKE_POST_OUTPUT_ACTION=procevent_surface_after_output
  wake "$reason"
}

run_check_process() {
  local c=$1
  shift
  if [ "${FM_CHECK_FORCE_FALLBACK:-0}" != 1 ] && command -v timeout >/dev/null 2>&1; then
    exec timeout "$CHECK_TIMEOUT" bash "$c" "$@"
  elif [ "${FM_CHECK_FORCE_FALLBACK:-0}" != 1 ] && command -v gtimeout >/dev/null 2>&1; then
    exec gtimeout "$CHECK_TIMEOUT" bash "$c" "$@"
  else
    # shellcheck disable=SC2016  # single quotes are deliberate: Perl expands its own variables.
    exec perl -e 'my $t = shift; my $owned = shift; my $pid = fork; die "fork failed" unless defined $pid; if (!$pid) { setpgrp(0, 0) unless $owned; exec @ARGV } my $group = $owned ? getpgrp(0) : $pid; my $stop = sub { $SIG{HUP} = $SIG{INT} = $SIG{TERM} = "IGNORE"; kill "TERM", -$group; select undef, undef, undef, 0.2; kill "KILL", -$group; waitpid $pid, 0; exit 124 }; local $SIG{ALRM} = $stop; local $SIG{HUP} = $stop; local $SIG{INT} = $stop; local $SIG{TERM} = $stop; alarm $t; waitpid $pid, 0; exit($? >> 8)' "$CHECK_TIMEOUT" "${FM_CHECK_OWNED_GROUP:-0}" bash "$c" "$@"
  fi
}

run_check() {
  ( run_check_process "$@" ) 2>/dev/null || true
}

FM_ACTIVE_CHECK_PID=
FM_ACTIVE_CHECK_PGID=
FM_CHECK_OUTPUT=
FM_CHECK_RESULT=
FM_CHECK_SIGNAL_PENDING=

fm_check_output_cleanup() {
  [ -z "$FM_CHECK_OUTPUT" ] || rm -f -- "$FM_CHECK_OUTPUT"
  FM_CHECK_OUTPUT=
}

fm_active_check_stop() {
  local pid=${FM_ACTIVE_CHECK_PID:-} pgid=${FM_ACTIVE_CHECK_PGID:-} i
  [ -n "$pid" ] || [ -n "$pgid" ] || return 0
  [ -z "$pgid" ] || kill -TERM -- "-$pgid" 2>/dev/null || true
  [ -z "$pid" ] || kill -TERM "$pid" 2>/dev/null || true
  i=0
  while [ -n "$pgid" ] && kill -0 -- "-$pgid" 2>/dev/null && [ "$i" -lt 20 ]; do
    sleep 0.01
    i=$((i + 1))
  done
  [ -z "$pgid" ] || kill -KILL -- "-$pgid" 2>/dev/null || true
  [ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null || true
  [ -z "$pid" ] || wait "$pid" 2>/dev/null || true
  i=0
  while [ -n "$pgid" ] && kill -0 -- "-$pgid" 2>/dev/null && [ "$i" -lt 100 ]; do
    sleep 0.01
    i=$((i + 1))
  done
  if [ -n "$pgid" ] && kill -0 -- "-$pgid" 2>/dev/null; then
    return 1
  fi
  FM_ACTIVE_CHECK_PID=
  FM_ACTIVE_CHECK_PGID=
}

run_check_capture() {
  local pgid
  fm_check_output_cleanup
  FM_CHECK_RESULT=
  FM_CHECK_OUTPUT=$(mktemp "$STATE/.fm-check-output.XXXXXX") || return 1
  chmod 0600 "$FM_CHECK_OUTPUT" || { fm_check_output_cleanup; return 1; }
  FM_CHECK_SIGNAL_PENDING=
  trap 'FM_CHECK_SIGNAL_PENDING=1' HUP INT TERM
  set -m
  ( FM_CHECK_OWNED_GROUP=1 run_check_process "$@" ) > "$FM_CHECK_OUTPUT" 2>/dev/null &
  FM_ACTIVE_CHECK_PID=$!
  FM_ACTIVE_CHECK_PGID=$FM_ACTIVE_CHECK_PID
  set +m
  pgid=$(ps -o pgid= -p "$FM_ACTIVE_CHECK_PID" 2>/dev/null | tr -d '[:space:]')
  trap 'exit 1' HUP INT TERM
  if [ -n "$pgid" ] && [ "$pgid" != "$FM_ACTIVE_CHECK_PGID" ]; then
    fm_active_check_stop || true
    fm_check_output_cleanup
    return 1
  fi
  [ -z "$FM_CHECK_SIGNAL_PENDING" ] || exit 1
  wait "$FM_ACTIVE_CHECK_PID" 2>/dev/null || true
  FM_ACTIVE_CHECK_PID=
  fm_active_check_stop || return 1
  FM_CHECK_RESULT=$(cat "$FM_CHECK_OUTPUT" 2>/dev/null || true)
  fm_check_output_cleanup
}

# 0 when any signaled status file carries a captain-relevant event in the bytes
# appended since this watcher last classified it. The start offset is the
# classified-position field in that file's .seen-* marker, and fm-classify-lib.sh's
# status-span contract owns both that format and what counts as actionable in
# the span. Reading the SPAN rather than the last line is what stops a later
# routine append - a `working:` note landing inside SIGNAL_GRACE below - from
# hiding the `needs-decision`, `blocked`, `failed`, or `done` event that arrived
# just before it: the .seen-* marker advances either way, so an event absorbed
# here is never re-read. Non-.status arguments (.turn-ended markers, which carry
# no verb) are skipped. A 1 here is NOT "benign" on its own: a no-verb signal,
# including a newly declared captain hold, still needs the authoritative working
# proof or the eligible opt-in bare turn-end pane-churn proof before it is benign.
# Also populates FM_SIGNAL_NEEDS_DECISION_FILES (space-separated status-file
# paths) with exactly the files whose newly classified span carries one of the
# decision-owned classes defined by the status-span contract, so the caller can
# route those - and only those - signal rows as main-only
# (docs/pi-supervision-branch.md). Stale and heartbeat rows retain their existing
# eligibility rules.
signal_files_actionable() {  # <status-file> ...
  local f task record rest endpoint ident needs_decision rc found=1
  FM_SIGNAL_SURFACE_ENDPOINTS=''
  FM_SIGNAL_NEEDS_DECISION_FILES=''
  for f in "$@"; do
    case "$f" in *.status) ;; *) continue ;; esac
    [ -e "$f" ] || [ -L "$f" ] || continue
    task=$(basename "$f"); task="${task%.status}"
    record=''; needs_decision=0
    status_span_first_actionable_record "$f" \
      "$(fm_wake_signal_seen_size "$STATE" "$f")" record needs_decision
    rc=$?
    [ "$rc" -eq 1 ] && [ -z "$record" ] && continue
    if [ "$rc" -eq 2 ]; then
      # Could not classify this log. Surface it rather than absorbing it, and
      # record NO classified endpoint for it below, so its content is classified
      # again once it is readable. The wake signature still advances, which is
      # what bounds this to one report per distinct file state.
      found=0
      continue
    fi
    endpoint=${record%%$'\t'*}; rest=${record#*$'\t'}; ident=${rest%%$'\t'*}
    FM_SIGNAL_SURFACE_ENDPOINTS="${FM_SIGNAL_SURFACE_ENDPOINTS}${f}"$'\t'"${endpoint}"$'\t'"${ident}"$'\n'
    if [ "$needs_decision" -eq 1 ]; then
      FM_SIGNAL_NEEDS_DECISION_FILES="${FM_SIGNAL_NEEDS_DECISION_FILES} ${f}"
    fi
    if [ "$rc" -eq 0 ] || [ "$needs_decision" -eq 1 ]; then
      found=0
    fi
  done
  return "$found"
}

# Surfaced-marker bookkeeping for the heartbeat backstop is owned by
# fm-push-transition-lib.sh because push and poll paths must write one format.
# Mark each actionable status log through the endpoint captured by the heartbeat
# scan. Called after the backstop enqueues its wake, so the same events are not
# re-surfaced by the next heartbeat.
mark_all_captain_relevant_surfaced() {
  local f endpoint ident rc=0
  while IFS=$(printf '\t') read -r f endpoint ident; do
    [ -n "$f" ] || continue
    if [ "$endpoint" = ERROR ]; then
      mark_surface_reported "$f" "$ident" || rc=1
    else
      mark_surfaced "$f" "$endpoint" "$ident" || rc=1
    fi
  done <<EOF
$FM_HEARTBEAT_SURFACE_ENDPOINTS
EOF
  return "$rc"
}

# Cheap heartbeat fleet-scan (the always-on twin of the daemon's catch-all). 0 if
# any status log carries a captain-relevant event past the position already
# surfaced to firstmate (.hb-surfaced-<task>). It walks every log rather than only
# those whose LAST line looks captain-relevant, because the event this backstop
# most needs to catch is precisely one a later routine append has already moved
# past. Pure detect, no side effects: the caller enqueues first, then marks
# surfaced. Because every captain-relevant signal/stale already marks itself
# surfaced when it wakes firstmate, this normally finds nothing and the heartbeat
# is absorbed; it surfaces only an event the per-wake path absorbed by mistake -
# the fail-safe backstop.
heartbeat_scan_finds_actionable() {
  local f task record rest endpoint ident rc found=1 sig marker
  FM_HEARTBEAT_SURFACE_ENDPOINTS=''
  for f in "$STATE"/*.status; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    task=$(basename "$f"); task="${task%.status}"
    record=$(status_span_first_actionable_record "$f" "$(hb_surfaced_offset "$task")")
    rc=$?
    [ "$rc" -eq 1 ] && [ -z "$record" ] && continue
    if [ "$rc" -eq 2 ]; then
      sig=$(status_observed_signature "$f")
      marker=$(_hb_surfaced_path "$task")
      status_presentation_marker_reported_matches "$marker" "$sig" && continue
      FM_HEARTBEAT_SURFACE_ENDPOINTS="${FM_HEARTBEAT_SURFACE_ENDPOINTS}${f}"$'\t'"ERROR"$'\t'"${sig}"$'\n'
      found=0
      continue
    fi
    endpoint=${record%%$'\t'*}; rest=${record#*$'\t'}; ident=${rest%%$'\t'*}
    FM_HEARTBEAT_SURFACE_ENDPOINTS="${FM_HEARTBEAT_SURFACE_ENDPOINTS}${f}"$'\t'"${endpoint}"$'\t'"${ident}"$'\n'
    [ "$rc" -eq 0 ] && found=0
  done
  return "$found"
}

# event_wait_or_sleep: the terminal wait of each supervision cycle. For a home
# with push-capable windows (herdr), it replaces the blind `sleep POLL` with a
# bounded wait on the backend's native transition stream, so a crew going
# `blocked` wakes the supervisor sub-second instead of after the stale-pane
# wedge timer. For every other home - no push-capable window, backend not
# capable, or the event path proven unreliable this process - it sleeps POLL,
# byte-for-byte today's behavior. The poll loop above still runs every cycle, so
# this only ever SHORTENS latency; it can never drop an escalation (the poll
# loop is the permanent fail-closed backstop). This preserves the single live
# supervision cycle: the reader is a short-lived subprocess of THIS watcher, not
# a second watcher, so every guard/beacon/arm/turn-end mechanism is unchanged.
event_wait_or_sleep() {
  local w b session first_backend="" first_session="" rec rc
  local windows=()
  while IFS= read -r w; do
    b=$(window_backend "$w")
    fm_backend_has_push "$b" || continue
    # Secondmate endpoints are supervised via status writes, not pane/agent
    # state (an idle or blocked secondmate agent pane is healthy by design), so
    # they are excluded from the fast escalation exactly as the stale loop skips
    # them.
    [ "$(window_kind "$w")" = secondmate ] && continue
    session=${w%%:*}
    if [ -z "$first_backend" ]; then first_backend=$b; first_session=$session; fi
    # One socket connection covers one backend+session; a home normally has a
    # single herdr session. A window in a different backend/session stays on the
    # poll path this cycle.
    if [ "$b" != "$first_backend" ] || [ "$session" != "$first_session" ]; then
      continue
    fi
    windows+=("$w")
  done < <(recorded_windows)

  if [ "${#windows[@]}" -eq 0 ]; then
    sleep "$POLL"
    return
  fi

  # Memoized capability probe (fm_backend_events_capable runs a heavy schema
  # read); re-probed only when the backend/session key changes.
  if [ "$_event_cap_key" != "$first_backend:$first_session" ]; then
    _event_cap_key="$first_backend:$first_session"
    if fm_backend_events_capable "$first_backend" "$first_session"; then
      _event_cap_ok=1
    else
      _event_cap_ok=0
    fi
    _event_cap_fails=0
  fi
  if [ "$_event_cap_ok" != 1 ]; then
    sleep "$POLL"
    return
  fi

  rec=$(FM_BACKEND_EVENTS_CAPABILITY_CONFIRMED=1 fm_backend_wait_transition "$first_backend" "$first_session" "$POLL" "$STATE" "${windows[@]}")
  rc=$?
  case "$rc" in
    0)
      _event_cap_fails=0
      handle_push_transition "$first_backend" "$first_session" "$rec"
      ;;
    2)
      # Event path unusable this cycle (connect/subscribe failure). Sleep the
      # budget and count toward the runtime-disable threshold; past it, drop to
      # pure polling for the rest of this watcher process.
      _event_cap_fails=$((_event_cap_fails + 1))
      [ "$_event_cap_fails" -ge "$EVENT_CAP_FAIL_MAX" ] && _event_cap_ok=0
      sleep "$POLL"
      ;;
    *)
      # 1: a clean full-budget wait with no actionable edge - the reader already
      # blocked ~POLL, so just continue; the next cycle re-scans.
      _event_cap_fails=0
      ;;
  esac
}

# --- Main entry: the runtime below runs only when this file is executed as a
# script. When sourced (unit tests loading the functions above), return here
# before acquiring the singleton lock or entering the blocking loop.
if [ "${BASH_SOURCE[0]}" != "$0" ]; then
  return 0
fi

# FM_PROCEVENT_LAUNCH_CONFIRM_SECONDS is validated here, at arm time, and an
# unusable value refuses to arm. This is deliberately NOT symmetry with the
# tunables above, which this watcher only defaults and never validates. The
# reason is specific: every supervision cycle runs `fm-procevent.sh reconcile`
# with its output and exit status discarded, and reconcile refuses an unusable
# window by name before it launches anything. Under this watcher that refusal
# is invisible - every cycle would exit early, no source would ever start, and
# the whole home would sit disarmed while presenting as supervised. A watcher
# that refuses to arm is loud through an existing, independent, proven path:
# the liveness guard's WATCHER DOWN banner in firstmate's own session. The
# message shape is reconcile's own, so the operator reads one refusal in both
# places. The refusal goes to stdout because bin/fm-watch-arm.sh relays the
# child's stdout and recognises `watcher: FAILED` as the typed failure line.
if ! fm_procevent_launch_confirm_seconds >/dev/null; then
  echo "watcher: FAILED - FM_PROCEVENT_LAUNCH_CONFIRM_SECONDS must be whole seconds from $FM_PROCEVENT_LAUNCH_CONFIRM_MIN_SECONDS to $FM_PROCEVENT_LAUNCH_CONFIRM_MAX_SECONDS"
  exit 1
fi

# The lock below is claimed before the recovery-marker transitions that follow
# it, and its release trap is only installed after them. A HUP, INT, or TERM in
# that window took the default disposition and killed this watcher holding the
# lock, leaving the evidence of a crash that never happened for the next watcher
# to recover. A bounded checkpoint's deadline lands there whenever load slows
# startup, so defer such a signal until the release trap is armed, then honor it.
# Bash can lose that deferral trap to a $(...) in this shell (5.2) or to a
# continue or break (any version), so the lock and recovery-marker calls below
# avoid both ("Startup-path substitutions" in bin/fm-wake-lib.sh); the
# already-running branch holds no lock and exits anyway.
WATCHER_SIGNAL_PENDING=0
trap 'WATCHER_SIGNAL_PENDING=1' HUP INT TERM
# This watcher's own pid, as recorded in the lock by fm_lock_claim (which writes
# ${BASHPID:-$$} from this same main shell). Read directly, never via a command
# substitution, so it matches the stored holder pid for the self-eviction check.
# Set before the release trap so a signal honored the moment it is armed still
# finds the lock this watcher owns.
WATCHER_PID=${BASHPID:-$$}

if ! fm_lock_try_acquire "$WATCH_LOCK"; then
  BEAT="$STATE/.last-watcher-beat"
  if [ -n "${FM_LOCK_HELD_PID:-}" ]; then
    if [ -e "$BEAT" ]; then
      beat_age=$(fm_path_age "$BEAT")
      if [ "$beat_age" -ge "$WATCHER_STALE_GRACE" ]; then
        echo "watcher: lock held by live pid $FM_LOCK_HELD_PID but heartbeat is stale for ${beat_age}s (>${WATCHER_STALE_GRACE}s); inspect or stop that watcher before re-arming." >&2
        exit 1
      fi
    elif [ "$(fm_path_age "$WATCH_LOCK")" -ge "$WATCHER_STALE_GRACE" ]; then
      echo "watcher: lock held by live pid $FM_LOCK_HELD_PID but no heartbeat exists; inspect or stop that watcher before re-arming." >&2
      exit 1
    fi
    echo "watcher: already running pid $FM_LOCK_HELD_PID"
  else
    echo "watcher: already running"
  fi
  exit 0
fi
WATCHER_RECOVERY_PENDING=0
if [ -n "${FM_LOCK_RECOVERED_PID:-}" ]; then
  WATCHER_RECOVERY_PENDING=1
fi
if [ "${FM_WATCH_HANDLING_SUCCESSOR:-0}" != 1 ]; then
  if ! fm_recovery_marker_reopen_announced "$WATCHER_DOWNTIME_MARKER"; then
    echo "watcher: recovery state could not be reopened safely; retaining stale lock evidence" >&2
    exit 1
  fi
fi
if ! fm_recovery_marker_arm_check "$WATCHER_DOWNTIME_MARKER"; then
  echo "watcher: recovery state could not be consumed safely; retaining stale lock evidence" >&2
  exit 1
fi
if [ "${FM_WATCH_HANDLING_SUCCESSOR:-0}" = 1 ]; then
  WATCHER_RECOVERY_PENDING=0
elif [ "$FM_RECOVERY_MARKER_ACTION" = recover ]; then
  WATCHER_RECOVERY_PENDING=1
fi
# Side-band ledger publication, detached from the poll loop.
#
# The poll loop owns the liveness beacon below, and fm-guard.sh reads that
# beacon's freshness as proof that supervision is alive. Publication is a
# side-band nicety bounded by FM_HOME_SUMMARY_TIMEOUT, but that bound is far
# larger than one poll and, in a home whose publication keeps failing, it is
# paid on every poll - so running it inline puts up to a full publication
# deadline between two beacon touches and can starve the guard's grace. Nothing
# in the poll depends on the ledger, so start it and move on: the beacon keeps
# advancing no matter how slow the publication is.
#
# The trade the detachment makes: a reader can briefly see a ledger that
# predates the event this poll just surfaced, where the inline call published
# first. Publication is eventually consistent by design and every reader
# re-derives current state from the owning home anyway, while beacon freshness
# is what the whole supervision chain rests on.
HOME_SUMMARY_PID=
home_summary_refresh_detached() {
  if [ -n "$HOME_SUMMARY_PID" ]; then
    if kill -0 "$HOME_SUMMARY_PID" 2>/dev/null; then
      return 0
    fi
    wait "$HOME_SUMMARY_PID" 2>/dev/null || true
    HOME_SUMMARY_PID=
  fi
  FM_HOME_SUMMARY_IF_IDLE=1 \
    "$SCRIPT_DIR/fm-home-summary-refresh.sh" --best-effort </dev/null >/dev/null 2>&1 &
  HOME_SUMMARY_PID=$!
}

RECONCILE_REQUEST_PID=
reconcile_requests_pending() {
  local request
  [ -d "$STATE/reconcile-notify" ] && [ ! -L "$STATE/reconcile-notify" ] || return 1
  for request in \
    "$STATE/reconcile-notify"/.processing-request-*.json \
    "$STATE/reconcile-notify"/request-*.json; do
    [ -f "$request" ] && [ ! -L "$request" ] && return 0
  done
  return 1
}

reconcile_requests_detached() {
  if [ -n "$RECONCILE_REQUEST_PID" ]; then
    if kill -0 "$RECONCILE_REQUEST_PID" 2>/dev/null; then
      return 0
    fi
    if ! wait "$RECONCILE_REQUEST_PID" 2>/dev/null; then
      triage_log "secondmate reconcile notify request deferred"
    fi
    RECONCILE_REQUEST_PID=
  fi
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    "$SCRIPT_DIR/fm-secondmate-reconcile.sh" process-requests </dev/null >/dev/null 2>&1 &
  RECONCILE_REQUEST_PID=$!
}

PR_POLL_CONTROL_LOCK=

pr_poll_control_release() {
  [ -z "$PR_POLL_CONTROL_LOCK" ] || fm_lock_release "$PR_POLL_CONTROL_LOCK" || return 1
  PR_POLL_CONTROL_LOCK=
}

watcher_cleanup() {
  local cleanup_status=0 owns_lock=0 transition=release-lock
  pr_poll_control_release || cleanup_status=1
  if [ "$(cat "$WATCH_LOCK/pid" 2>/dev/null || true)" = "${WATCHER_PID:-}" ]; then
    owns_lock=1
    if [ "${WATCHER_RECOVERY_PENDING:-0}" -eq 1 ] \
      && [ "${FM_WATCH_DELIVERED_REASON:-}" = "check: rearm-resurface" ]; then
      transition=release-lock-existing
    fi
  fi
  fm_active_check_stop || cleanup_status=1
  fm_check_output_cleanup
  fm_custom_check_snapshot_cleanup
  if [ "$owns_lock" -eq 1 ] \
    && ! fm_recovery_transition "$WATCHER_DOWNTIME_MARKER" "$transition" "$WATCH_LOCK" downtime "$EXIT_LOCK_TIMEOUT"; then
    echo "watcher: recovery state could not be persisted; retaining stale lock evidence" >&2
    cleanup_status=1
  fi
  return "$cleanup_status"
}
trap watcher_cleanup EXIT
trap 'exit 1' HUP INT TERM
[ "$WATCHER_SIGNAL_PENDING" -eq 0 ] || exit 1
printf '%s\n' "$FM_HOME" > "$WATCH_LOCK/fm-home" || true
printf '%s\n' "$WATCH_PATH" > "$WATCH_LOCK/watcher-path" || true
# shellcheck disable=SC2034 # Consumed by wake() in the separately linted transition owner.
FM_WATCH_DELIVERY_PID=$WATCHER_PID
FM_WATCH_DELIVERY_IDENTITY=$(fm_pid_identity "$WATCHER_PID" 2>/dev/null || true)
printf '%s\n' "$FM_WATCH_DELIVERY_IDENTITY" > "$WATCH_LOCK/pid-identity" 2>/dev/null || true

[ -e "$STATE/.last-heartbeat" ] || touch "$STATE/.last-heartbeat"

# A merged poll may have queued its terminal wake and then lost the process
# between receipt publication and fixed-path removal.
# Finish only identity-bound retirement receipts before any check can run.
if ! fm_pr_poll_retirement_recover_all "$STATE" "$SCRIPT_DIR/fm-pr-poll.sh"; then
  reason="check: rejected unauthenticated PR poll retirement receipts:$FM_PR_POLL_RETIREMENT_REJECTED"
  fm_wake_append check pr-poll-retirement "$reason" || exit 1
  touch "$STATE/.last-check"
  wake "$reason"
fi

# Shared by both the first-notification and already-notified paths below so
# the retirement sequence (bin/fm-pr-lib.sh) is stated once.
retire_merged_pr_poll() {  # <id>
  local id=$1
  if fm_pr_poll_retirement_publish "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh" merged; then
    fm_pr_poll_retirement_recover_one "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh" \
      || triage_log "merged PR poll retirement remains recoverable for $id"
  else
    triage_log "merged PR poll retirement deferred because its canonical snapshot changed for $id"
  fi
}

resurface_after_downtime() {
  # Handling successors already have a predecessor-delivered wake on the way.
  # Re-announcing from this cycle is what turned a lost handshake into an
  # unbounded recovery loop; stay in the poll loop and supervise instead.
  if [ "${FM_WATCH_HANDLING_SUCCESSOR:-0}" = 1 ]; then
    return 0
  fi
  if [ "$WATCHER_RECOVERY_PENDING" -ne 1 ]; then
    if ! fm_recovery_marker_arm_check "$WATCHER_DOWNTIME_MARKER"; then
      echo "watcher: recovery state could not be consumed safely" >&2
      exit 1
    fi
    [ "$FM_RECOVERY_MARKER_ACTION" = recover ] || return 0
  fi
  wake "check: rearm-resurface"
}

while :; do
  # Self-eviction: if the singleton lock no longer names this process, a second
  # watcher has taken over (e.g. a transient duplicate from a racy arm). Stand
  # down so the rightful singleton continues alone. The EXIT trap's release
  # no-ops because the lock pid is not ours, so the survivor's lock is untouched.
  # This makes any duplicate self-resolve within one poll instead of persisting
  # and doubling every wake.
  if [ "$(cat "$WATCH_LOCK/pid" 2>/dev/null || true)" != "$WATCHER_PID" ]; then
    exit 0
  fi

  # Liveness beacon for fm-guard.sh: a fresh mtime here means a watcher is
  # alive. Supervision scripts warn when this goes stale with tasks in flight.
  touch "$STATE/.last-watcher-beat"

  # Invalidate this poll's build-slot snapshot: one read serves every window of
  # a cycle, and the next cycle must see the machine as it is by then.
  TASK_SHELL_HOLDERS_READ=1

  if [ "$(age_of "$STATE/home-summary.json")" -ge "$HOME_SUMMARY_INTERVAL" ]; then
    home_summary_refresh_detached
  fi

  # Bearings publishes reconcile asks as local one-shot request files and
  # returns before any mate delivery. Supervision owns their later delivery;
  # a skipped or failed request remains durable for another poll.
  if reconcile_requests_pending; then
    reconcile_requests_detached
  fi

  # Parent-owned secondmate pending-reply reconciliation: resolve correlated
  # parent reports, observe backend busy/idle turn completion, send one recovery
  # repost after grace, and escalate once if the recovery turn is also missed.
  # No conversation scraping; unresolved records are never silently expired.
  fm_pending_reply_tick "$STATE" || true

  # A live secondmate endpoint does not prove that its own wake loop is alive.
  # Observe the foreign queue before the rest of this cycle so an aged row wakes
  # the parent without consuming or rewriting the receiving home's record.
  secondmate_wake_stall_tick || {
    echo "watcher: secondmate wake-loop observation failed" >&2
    exit 1
  }

  # Process-to-event liveness repair. This never discovers a result by polling:
  # each registered source has its own child blocking on that source, and this
  # only republishes results already captured durably and restarts a source
  # whose owner is gone. It is a no-op with nothing registered.
  if [ -d "$STATE/procevent" ]; then
    FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-procevent.sh" reconcile >/dev/null 2>&1 || true
  fi
  # Then deliver any queued-but-unsurfaced result, including one a runner
  # published while this watcher was between cycles.
  procevent_surface_queued

  # A process-event result carries richer adapter-owned wake context than the
  # generic recovery reason, so give that owner first refusal.
  resurface_after_downtime

  # The existing poll loop also owns the bounded inactive-outcome cadence.
  # This is mechanical and silent unless a durable terminal-outcome obligation
  # was created, so quiet cycles never wake firstmate or consume model tokens.
  inactive_out=
  if inactive_out=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    "$SCRIPT_DIR/fm-inactive-reconcile.sh" scan 2>/dev/null); then
    if [ -n "$inactive_out" ]; then
      wake "check: inactive-outcome"
    fi
  else
    triage_log "inactive-outcome reconciliation unavailable"
  fi

  # Idle-fleet detection on its own bounded cadence. Most cycles skip it
  # entirely, and a cycle that does evaluate it reads only this home's own
  # records unless a slot is actually free. It cannot starve the sweeps below:
  # it wakes at most once per FM_IDLE_FLEET_RESURFACE_SECS.
  idle_fleet_tick || {
    echo "watcher: idle-fleet detection failed" >&2
    exit 1
  }

  # Unrecorded-PR detection on its own bounded cadence; it queries the forge
  # only when some task of this home has a branch and no recorded PR.
  unrecorded_pr_tick || {
    echo "watcher: unrecorded-PR detection failed" >&2
    exit 1
  }

  # Slow per-task checks (firstmate writes these, e.g. a merged-PR poll).
  # Time-based via .last-check mtime so the cadence survives watcher restarts.
  # Evaluated BEFORE the signal scan: wake() exits the cycle, so a check placed
  # after the signal scan would be starved whenever a chatty sibling crewmate
  # keeps producing signals - the slow poll (e.g. merge detection) would then
  # never run until the fleet went quiet. Checks are due only every
  # CHECK_INTERVAL, so most cycles skip this block and fall straight through.
  # No state check runs as written: the byte-identified Relay shim dispatches
  # the trusted bin/fm-x-poll.sh, a PR poll dispatches its validated sidecar
  # data through the trusted bin/fm-pr-poll.sh and, for a pull request this home
  # asked to merge, bin/fm-pr-queue-poll.sh, a custom check registered by
  # bin/fm-check-register.sh runs from a hash-validated private snapshot, and
  # every other state check is rejected without execution.
  if [ "$(age_of "$STATE/.last-check")" -ge "$CHECK_INTERVAL" ]; then
    rejected_checks=
    for c in "$STATE"/*.check.sh; do
      [ -e "$c" ] || continue
      is_pr_poll=0
      if [ "$(basename "$c")" = x-watch.check.sh ]; then
        if fmx_poll_shim_valid "$c" "$FM_HOME" "$FM_ROOT" \
          && [ -f "$FM_ROOT/bin/fm-x-poll.sh" ] && [ ! -L "$FM_ROOT/bin/fm-x-poll.sh" ]; then
          FM_HOME="$FM_HOME" run_check_capture "$FM_ROOT/bin/fm-x-poll.sh" || exit 1
          out=$FM_CHECK_RESULT
        else
          rejected_checks="$rejected_checks $c"
          continue
        fi
      else
        id=$(basename "$c" .check.sh)
        if fm_pr_poll_snapshot_capture "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh"; then
          is_pr_poll=1
          provider=$FM_PR_POLL_SNAPSHOT_PROVIDER
          url=$FM_PR_POLL_SNAPSHOT_URL
          host=$FM_PR_POLL_SNAPSHOT_HOST
          path=$FM_PR_POLL_SNAPSHOT_PATH
          number=$FM_PR_POLL_SNAPSHOT_NUMBER
          PR_POLL_CONTROL_LOCK="$STATE/.control-$id.lock"
          fm_lock_acquire_wait "$PR_POLL_CONTROL_LOCK" || exit 1
          if ! fm_pr_poll_snapshot_matches "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh"; then
            pr_poll_control_release || exit 1
            triage_log "PR poll for $id changed before its validated check; skipping the stale snapshot"
            continue
          fi
          run_check_capture "$SCRIPT_DIR/fm-pr-poll.sh" --validated \
            "$provider" "$url" "$host" "$path" "$number" || exit 1
          out=$FM_CHECK_RESULT
          # Only a pull request this home asked to merge is also asked whether
          # it has left a merge queue without merging.
          if [ -z "$out" ] && fm_pr_queue_record_read "$STATE" "$id" \
              "$provider" "$host" "$path" "$number"; then
            run_check_capture "$SCRIPT_DIR/fm-pr-queue-poll.sh" \
              "$url" "$FM_PR_QUEUE_NEWER_THAN" || exit 1
            out=$FM_CHECK_RESULT
          fi
        elif fm_custom_check_snapshot_prepare "$STATE" "$id"; then
          custom_snapshot=$FM_CUSTOM_CHECK_SNAPSHOT
          run_check_capture "$custom_snapshot" || exit 1
          out=$FM_CHECK_RESULT
          fm_custom_check_snapshot_cleanup
        else
          fm_custom_check_snapshot_cleanup
          rejected_checks="$rejected_checks $c"
          continue
        fi
      fi
      if [ -n "$out" ]; then
        reason="check: $c: $out"
        if [ "$is_pr_poll" -eq 1 ] && [ "$out" = merged ]; then
          if ! fm_merge_authority_read "$STATE" "$id" \
              "$provider" "$host" "$path" "$number"; then
            triage_log "no matching persisted merge authority for $id; recording an external merge outcome"
          fi
          merge_authority=$FM_MERGE_AUTHORITY
          merge_authority_record_identity=$FM_MERGE_AUTHORITY_RECORD_IDENTITY
          merge_outcome_rc=0
          fm_merge_outcome_report "$FM_HOME" "$STATE" "$id" "$url" poll \
            "$merge_authority" || merge_outcome_rc=$?
          if [ "$merge_outcome_rc" -ne 0 ]; then
            triage_log "merge outcome for $id could not be recorded (rc=$merge_outcome_rc)"
            exit 1
          fi
          if [ -n "$merge_authority_record_identity" ] \
            && ! fm_merge_authority_remove_if_matches "$STATE" "$id" \
              "$provider" "$host" "$path" "$number" "$merge_authority" \
              "$merge_authority_record_identity"; then
            triage_log "published merge outcome for $id but could not retire its authority record"
            exit 1
          fi
          retire_merged_pr_poll "$id"
          pr_poll_control_release || exit 1
          touch "$STATE/.last-check"
          if [ "$FM_MERGE_OUTCOME_ALREADY_RECORDED" = true ]; then
            triage_log "absorbed duplicate merged PR poll result for $id"
            continue
          fi
          wake "$reason"
        fi
        if [ "$is_pr_poll" -eq 1 ]; then
          case "$out" in
            "merge-queue-removed $url at="*)
              # The wake is durable before the removal is recorded as reported,
              # so an interruption repeats it rather than losing it.
              fm_wake_append check "$c" "$reason" || exit 1
              removed_at=${out#"merge-queue-removed $url at="}
              fm_pr_queue_record_write "$STATE" "$id" \
                  "$provider" "$host" "$path" "$number" "${removed_at%% *}" \
                || triage_log "merge queue removal for $id could not be recorded as reported"
              pr_poll_control_release || exit 1
              touch "$STATE/.last-check"
              wake "$reason"
              ;;
          esac
        fi
        pr_poll_control_release || exit 1
        fm_wake_append check "$c" "$reason" || exit 1
        touch "$STATE/.last-check"
        wake "$reason"
      fi
      pr_poll_control_release || exit 1
    done
    if [ -n "$rejected_checks" ]; then
      reason="check: rejected unauthenticated state checks:$rejected_checks"
      fm_wake_append check unauthenticated-state-checks "$reason" || exit 1
      touch "$STATE/.last-check"
      wake "$reason"
    fi
    touch "$STATE/.last-check"
  fi

  # On the first changed signal, linger one grace period and re-scan before
  # classifying: a crewmate's final status write and the same turn's turn-end
  # hook land seconds apart, and reporting them as separate actionable wakes
  # costs a full firstmate turn each. The re-scan also picks up a newer
  # signature for an already-pending file (last write wins below).
  pending=$(scan_signals)
  if [ -n "$pending" ]; then
    sleep "$SIGNAL_GRACE"
    pending=$(printf '%s\n%s' "$pending" "$(scan_signals)")
    # The final coalesced signal set is the watcher-carried status-change
    # trigger for this home's published summary. Start it before either
    # surfacing or absorbing the signal, but never wait on it: see
    # home_summary_refresh_detached for why publication stays off the beacon's
    # path. Publication failure stays side-band.
    home_summary_refresh_detached
    files=""
    while IFS=$(printf '\t') read -r sf sig f; do
      [ -n "$sf" ] || continue
      case " $files " in *" $f "*) ;; *) files="$files $f" ;; esac
    done <<EOF
$pending
EOF
    reason="signal:$files"
    # Triage: a signal is ACTIONABLE when any of these holds (cheapest first):
    #   - the away-mode daemon owns triage (afk) and wants every wake;
    #   - any status file gained a captain-relevant event since it was last
    #     classified (its whole new span, not merely its last line);
    #   - or it is a no-verb wake (a bare turn-end, a working: note) with no
    #     positive evidence the crew is still executing - the crew stopped its turn
    #     with no actively-running pipeline and no busy pane, so it may be done
    #     (even via an interactive menu that wrote no done: status), waiting on a
    #     decision, or wedged. Absorbing such a turn-end is exactly the
    #     swallowed-finish this change guards against.
    # Positive evidence is either an authoritative provably-working verdict or, in a
    # home that opts in with config/turnend-churn-absorb and for a BARE turn-end
    # alone, a pane that rendered something since the previous poll
    # (signal_turnend_panes_churned) - the only proof available to a harness whose
    # busy state has no verified semantic source, bounded so it cannot defer that
    # task's turn-ends forever. Absorb stays evidence-driven: with neither proof the
    # wake surfaces exactly as before.
    # A bare turn-end whose worker's latest word is still an unresolved `paused:`
    # wait is also benign, on that wait's own recheck cadence
    # (signal_declared_pause_disposition), whatever the pane evidence says.
    # Actionable -> enqueue, advance .seen-* markers, exit. Benign (a no-verb wake
    # whose crew is still executing) in always-on mode -> advance the markers so it
    # will not re-fire, log, and keep blocking without enqueuing. Both evidence
    # checks are costly (a bounded no-mistakes call, then a pane capture), so the ||
    # ordering evaluates them ONLY for a non-afk signal with no captain-relevant
    # status span, and the capture only once the authoritative verdict comes up short.
    FM_SIGNAL_SURFACE_ENDPOINTS=''
    FM_SIGNAL_NEEDS_DECISION_FILES=''
    # shellcheck disable=SC2086  # $files is a space-separated status-path list (ids carry no spaces)
    signal_files_actionable $files
    signal_actionable=$?
    # A decision-owned file's queued row payload is marked "needs-decision:"
    # instead of the ordinary "signal:" below (other files in the same batch
    # keep the ordinary payload). The wake reason line itself, and every
    # harness-arm consumer that pattern-matches it, stays byte-identical -
    # only the per-row payload changes. Two readers branch on that payload:
    # docs/pi-supervision-branch.md's Pi-only branch dispatcher, to keep a
    # decision-owned row off the supervision branch (fm-branch-dispatch.ts,
    # fm-primary-pi-watch.ts), and the away daemon, whose handle_durable_wakes
    # passes it to handle_wake (see the comment above handle_wake in
    # bin/fm-supervise-daemon.sh).
    # shellcheck disable=SC2086  # same space-separated status-path list
    signal_pause_disposition=1
    if ! afk_present && [ "$signal_actionable" -ne 0 ]; then
      # shellcheck disable=SC2086  # same space-separated status-path list
      signal_declared_pause_disposition $files
      signal_pause_disposition=$?
    fi
    # shellcheck disable=SC2086  # same space-separated status-path list
    if afk_present || [ "$signal_actionable" -eq 0 ] || [ "$signal_pause_disposition" -eq 2 ] \
      || { [ "$signal_pause_disposition" -ne 0 ] \
        && ! signal_crew_provably_working $files && ! signal_turnend_panes_churned $files; }; then
      while IFS=$(printf '\t') read -r sf sig f; do
        [ -n "$sf" ] || continue
        file_reason="$reason"
        case " $FM_SIGNAL_NEEDS_DECISION_FILES " in *" $f "*) file_reason="needs-decision:$files" ;; esac
        fm_wake_append signal "$(basename "$f")" "$file_reason" || exit 1
      done <<EOF
$pending
EOF
      # The wake signature advances for every file in this batch, including one
      # whose span could not be classified: it has now been reported, and this is
      # what bounds an unreadable log to one report per distinct file state. Only
      # a SUCCESSFULLY classified log commits a classification position below, so
      # an unreadable log's content is still classified once it becomes readable.
      while IFS=$(printf '\t') read -r sf sig f; do
        [ -n "$sf" ] || continue
        case "$f" in
          *.status)
            fm_wake_status_reported_commit "$STATE" "$f" "$sig" || true
            mark_surface_reported "$f" "$sig" || true
            ;;
          *) printf '%s' "$sig" > "$sf" ;;
        esac
      done <<EOF
$pending
EOF
      while IFS=$(printf '\t') read -r f surface_end surface_ident; do
        [ -n "$f" ] || continue
        fm_wake_status_seen_commit "$STATE" "$f" "$surface_end" "$surface_ident" || true
        mark_surfaced "$f" "$surface_end" "$surface_ident"
      done <<EOF
$FM_SIGNAL_SURFACE_ENDPOINTS
EOF
      wake "$reason"
    else
      while IFS=$(printf '\t') read -r sf sig f; do
        [ -n "$sf" ] || continue
        case "$f" in *.status) ;; *) printf '%s' "$sig" > "$sf" ;; esac
      done <<EOF
$pending
EOF
      signal_commit_error=0
      while IFS=$(printf '\t') read -r f surface_end surface_ident; do
        [ -n "$f" ] || continue
        fm_wake_status_seen_commit "$STATE" "$f" "$surface_end" "$surface_ident" \
          || signal_commit_error=1
      done <<EOF
$FM_SIGNAL_SURFACE_ENDPOINTS
EOF
      if [ "$signal_commit_error" -ne 0 ]; then
        while IFS=$(printf '\t') read -r sf sig f; do
          [ -n "$sf" ] || continue
          fm_wake_append signal "$(basename "$f")" "$reason" || exit 1
        done <<EOF
$pending
EOF
        wake "$reason"
      fi
      triage_log "absorbed benign $reason"
    fi
  fi

  # Layer 1 backbone: pane staleness. Two consecutive identical hashes with no busy
  # signature means the crewmate finished, is waiting, or is wedged. Each distinct
  # stale hash is surfaced, absorbed, or timed toward escalation once (.stale-*
  # remembers the hash already classified, or the declaration a busy pane's
  # crossed turn bound already handed to the away-mode daemon).
  while IFS= read -r w; do
    kind=$(window_kind "$w")
    task=$(window_to_task "$w" "$STATE")
    # Steering-inbox loss detection runs before the secondmate stale
    # exemption below, because a mate's steers land in an inbox too.
    [ -z "$task" ] || inbox_steer_check "$w" "$task"
    key=$(window_key "$w")
    last=$(status_declared_line "$STATE/$task.status")
    if ! status_is_paused_or_captain_held "$last" && [ -e "$STATE/.paused-$key" ]; then
      clear_pause_tracking "$key"
    fi
    # An idle secondmate endpoint is healthy by design, so a mate is admitted to
    # the pane-stale path ONLY to serve a status-declared wait's bounded
    # re-surface. This gate reads the shared predicate rather than the pause verb
    # alone so it includes a declared `captain-held` status. A hold recorded only
    # in the backlog while the mate still says `working:` or `done:` is outside
    # this guard: reaching it would require backlog reads for windows this gate
    # deliberately skips, putting that read on the ordinary poll hot path.
    if [ "$kind" = secondmate ] && ! status_is_paused_or_captain_held "$last"; then
      continue
    fi
    tail40=$(fm_backend_capture "$(window_backend "$w")" "$w" 40 "$(window_label "$w")" 2>/dev/null) || continue
    h=$(printf '%s' "$tail40" | hash_pane)
    hf="$STATE/.hash-$key"
    cf="$STATE/.count-$key"
    sf="$STATE/.stale-$key"
    ssf="$STATE/.stale-since-$key"
    ewf="$STATE/.wedge-escalations-$key"
    pf="$STATE/.paused-$key"   # flag: this key's stale is using the bounded pause cadence
    prev=$(cat "$hf" 2>/dev/null || true)
    # Awaiting landing: finished work firstmate is holding sits on a quiet pane by
    # design, whether its agent was stopped deliberately or left alive and idle,
    # and it has no worker action outstanding, so it was never eligible for the
    # stale alarm or the wedge ladder. The owner decides the state; this only reads
    # it. The pane observation is still recorded, so the churn evidence above and a
    # later exit from the state see the pane as it really is, and only the triage
    # below is skipped. Every per-hash position the window held - the stale
    # classification, the wedge timer, the escalation count - is dropped, so the
    # task holds no place on the ladder while quiet, and one that leaves the state
    # (a new status event, or a landing target that stopped matching) is classified
    # afresh rather than resuming a timer that measured legitimately quiet time.
    if fm_awaiting_landing "$task" "$STATE"; then
      if [ "$h" = "$prev" ]; then
        echo $(( $(cat "$cf" 2>/dev/null || echo 0) + 1 )) > "$cf"
      else
        printf '%s' "$h" > "$hf"
        echo 0 > "$cf"
      fi
      clear_stale_hash_tracking "$key"
      continue
    fi
    # Busy match: a backend's native semantic state when available (herdr), else
    # the last 6 non-blank lines only (the TUI footer area, where every verified
    # harness renders its busy indicator) so busy-looking strings in displayed
    # content cannot suppress stale detection. Read once per window per poll and
    # reused below so a busy verdict is consistent within one cycle.
    busy_state=$(window_busy_state "$w" "$tail40")
    if [ "$busy_state" = busy ]; then busy_now=0; else busy_now=1; fi
    if [ "$h" = "$prev" ]; then
      n=$(( $(cat "$cf" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "$cf"
      if [ "$n" -ge 2 ] && [ "$busy_now" -ne 0 ]; then
        # The pane is idle/stale at hash $h. Triage decides whether this wakes
        # firstmate. Detection itself is unchanged from above.
        if stopped_agent_hold "$w" "$task" "$key" "$h"; then
          :
        elif [ "$kind" = secondmate ]; then
          case "$(pause_state_class "$w" "$task")" in
            paused) handle_paused_stale "$w" "$task" "$h" ;;
            *)      clear_pause_tracking "$key" ;;
          esac
        elif afk_present; then
          # Daemon owns triage: one-shot per distinct stale hash, as before,
          # except that a captain-held pane is never handed over while the
          # away-posture record exists (captain_held_silenced).
          if captain_held_silenced "$last"; then
            printf '%s' "$h" > "$sf"
            triage_log "absorbed stale (captain-held, never rechecked while the away-posture record exists): $w"
          elif [ "$(cat "$sf" 2>/dev/null || true)" != "$h" ]; then
            fm_wake_append stale "$w" "stale: $w" || exit 1
            printf '%s' "$h" > "$sf"
            wake "stale: $w"
          fi
        elif stale_is_terminal "$w" "$STATE"; then
          # The log's last line is captain-relevant - but that alone is not
          # proof the crew is actually done: a crew's own status log gets no
          # new entry once firstmate hands it to a no-mistakes validation
          # (AGENTS.md's sparse status-reporting contract), so the log can
          # keep showing a "done:"/needs-decision/blocked leftover from
          # BEFORE that validation started for the run's entire (possibly
          # many-minutes) duration, while stale_is_terminal - which has no
          # run-step awareness - keeps reporting it as still-current on every
          # poll. Root cause of the 2026-07 herdr false-surface incidents: a
          # validating crew was surfaced as stale every few minutes despite an
          # actively-running pipeline, purely because of this stale leftover
          # line. On a NEW hash, give an active run/busy pane (the same
          # authoritative source fm-crew-state.sh itself already prioritizes
          # over the log) a chance to override before trusting the log.
          if [ "$(cat "$sf" 2>/dev/null || true)" != "$h" ]; then
            if crew_is_provably_working "$(window_to_task "$w" "$STATE")"; then
              printf '%s' "$h" > "$sf"
              date +%s > "$ssf"
              clear_write_tracking "$key"
              triage_log "absorbed stale (provably working, overriding a stale captain-relevant status): $w"
            elif captain_call_stale_bound "$key" "$task"; then
              # The line is captain-relevant and stays so, but the backlog says
              # the captain already holds this work: further NEW pane hashes with
              # the same status-log state have nothing to add while they are
              # deciding. Only that new-hash repetition is bounded - the first
              # sight already alarmed, a new hash inside the window is absorbed,
              # and a new hash after it alarms again. A stable hash stays as inert
              # here as it already was after a first terminal alarm.
              printf '%s' "$h" > "$sf"
              rm -f "$ssf"
              clear_write_tracking "$key"
              triage_log "absorbed stale (open captain call already surfaced for this status): $w"
            else
              fm_wake_append stale "$w" "stale: $w" || exit 1
              triage_log_surfaced_stale "$w" "terminal status"
              stale_wait_record "$key"
              printf '%s' "$h" > "$sf"
              rm -f "$ssf"
              clear_write_tracking "$key"
              stale_status="$STATE/$(window_to_task "$w" "$STATE").status"
              stale_record=$(status_span_first_actionable_record "$stale_status" 0)
              case $? in
                0|1) stale_end=${stale_record%%$'\t'*}; stale_rest=${stale_record#*$'\t'}; stale_ident=${stale_rest%%$'\t'*} ;;
                *) stale_end=''; stale_ident='' ;;
              esac
              mark_surfaced "$stale_status" "$stale_end" "$stale_ident"
              wake "stale: $w"
            fi
          elif [ -e "$ssf" ]; then
            # This exact hash was already overridden as provably-working (a
            # wedge timer is running for it) - keep treating it that way
            # without re-reading the crew state every poll, and without
            # letting the still-captain-relevant log line re-surface it.
            wedge_timer_check "$w" "$ssf" "stale (overridden terminal status)" "$ewf" "$task"
          fi
          # else: already surfaced as genuinely terminal on a prior poll of
          # this same hash - nothing left to do (matches the original,
          # unmodified terminal-status behavior).
        else
          # Non-terminal stale: a crew gone quiet without a captain-relevant status.
          # Decided once per distinct stale hash (the costly state reads run only
          # on first sight, never every poll) via pause_state_class, which returns:
          #   - working: an actively-running pipeline legitimately sits on a static
          #     pane (e.g. waiting on CI), so absorb and start the wedge timer so a
          #     genuinely frozen run still escalates past STALE_ESCALATE_SECS;
          #   - paused: a declared wait pause_state_class admits (its header owns which
          #     liveness evidence each kind of crew must supply), so absorb on the long
          #     PAUSE_RESURFACE_SECS cadence instead of wedge-escalating;
          #   - none: no running pipeline, no exact busy verdict, no admitted declared wait.
          #     Surface immediately so firstmate inspects the inconclusive state
          #     (it may be done via an interactive menu that wrote no done: status,
          #     waiting on a decision, or wedged) instead of leaving the finish to
          #     wait out the timer.
          # Before any of that: the worker may have ENDED ITS TURN while a run
          # of its own is still in flight, or just after one finished with
          # nobody left to collect the result. That pairing is neither a healthy
          # declared wait nor a wedge, and answering it as either is what cost
          # two lane runs in two days, so it is decided first and on its own
          # terms (task_shell_triage's header owns the three outcomes). It falls
          # through untouched whenever the turn is not positively over.
          task=$(window_to_task "$w" "$STATE")
          if task_shell_triage "$w" "$task" "$busy_state"; then
            :
          elif [ "$(cat "$sf" 2>/dev/null || true)" != "$h" ]; then
            case "$(pause_state_class "$w" "$task")" in
              working)
                clear_pause_tracking "$key"
                printf '%s' "$h" > "$sf"
                date +%s > "$ssf"
                triage_log "absorbed non-terminal stale (provably working): $w"
                ;;
              paused)
                handle_paused_stale "$w" "$task" "$h"
                ;;
              *)
                surface_nonterminal_stale "$w" "$h"
                ;;
            esac
          else
            if [ -e "$pf" ] || status_is_paused_or_captain_held "$(status_declared_line "$STATE/$task.status")"; then
              case "$(pause_state_class "$w" "$task")" in
                paused)  handle_paused_stale "$w" "$task" "$h" ;;
                working) clear_pause_state "$key"
                         printf '%s' "$h" > "$sf"
                         wedge_timer_check "$w" "$ssf" "non-terminal stale (provably working after a declared pause)" "$ewf" "$task"
                         triage_log "absorbed non-terminal stale (provably working): $w" ;;
                *)       handle_paused_stale "$w" "$task" "$h" ;;
              esac
            else
              wedge_timer_check "$w" "$ssf" "non-terminal stale" "$ewf" "$task"
            fi
          fi
        fi
      else
        # Pane busy or not yet stably stale: reset pending escalation bookkeeping,
        # unless a genuinely busy pane has gone too long with no completed turn -
        # then route it through busy_turn_bound_check, which hands the crossed
        # bound to the same wedge timer unless the crew declared the wait itself.
        paused_bound=1
        if [ "$busy_now" -eq 0 ] && busy_turn_over_age "$task"; then
          busy_turn_bound_check "$w" "$task" "$h" "$ssf" "$ewf" && paused_bound=0
        else
          rm -f "$ssf" "$ewf"
          clear_write_tracking "$key"
          clear_task_shell_tracking "$key"
        fi
        # A busy pane normally means real work resumed, so stale pause bookkeeping
        # is cleared - but not in the same poll the declared-pause cadence just
        # recorded it, or the re-surface throttle it depends on would be erased and
        # the pause would re-surface every poll instead of once per long cadence.
        if [ "$paused_bound" -ne 0 ] && [ -e "$pf" ] && { [ "$n" -ge 2 ] || ! status_is_paused_or_captain_held "$(status_declared_line "$STATE/$(window_to_task "$w" "$STATE").status")"; }; then
          clear_pause_tracking "$key"
        fi
      fi
    else
      printf '%s' "$h" > "$hf"
      echo 0 > "$cf"
      paused_bound=1
      if [ "$busy_now" -eq 0 ] && busy_turn_over_age "$task"; then
        busy_turn_bound_check "$w" "$task" "$h" "$ssf" "$ewf" && paused_bound=0
      else
        rm -f "$ssf" "$ewf"
        clear_write_tracking "$key"
        clear_task_shell_tracking "$key"
      fi
      task=$(window_to_task "$w" "$STATE")
      if ! afk_present && status_is_paused_or_captain_held "$(status_declared_line "$STATE/$task.status")" && [ "$busy_now" -ne 0 ]; then
        case "$(pause_state_class "$w" "$task")" in
          paused) handle_paused_stale "$w" "$task" "$h" ;;
          # Inconclusive, but the declared wait itself still stands, so only the
          # per-hash bookkeeping resets. The re-surface throttle bounds the
          # DECLARATION, not the pane hash: an idle parked pane whose display
          # ticks (a clock, a token counter) changes hash without changing what
          # is being waited on, and clearing the throttle here would hand that
          # same wait a fresh window on every tick - the first sight of each new
          # hash reaches surface_nonterminal_stale below, so the whole declared
          # wait would re-alarm far inside PAUSE_RESURFACE_SECS.
          none)   clear_stale_hash_tracking "$key" ;;
          *)      clear_pause_tracking "$key" ;;
        esac
      elif [ "$paused_bound" -ne 0 ] && [ -e "$pf" ]; then
        # Same rule as the stable-hash branch: never clear pause bookkeeping the
        # declared-pause cadence recorded on this very poll.
        clear_pause_tracking "$key"
      fi
    fi
  done < <(recorded_windows)

  # Heartbeat: the watcher runs a cheap fleet-scan at a regular cadence no matter
  # what. Time-based via .last-heartbeat mtime; interval doubles per consecutive
  # no-change heartbeat (idle fleet) up to HEARTBEAT_MAX, and resets on any
  # surfaced non-heartbeat wake.
  streak=$(cat "$STATE/.heartbeat-streak" 2>/dev/null || echo 0)
  [ "$streak" -gt 12 ] && streak=12
  hb=$(( HEARTBEAT * (1 << streak) ))
  [ "$hb" -gt "$HEARTBEAT_MAX" ] && hb=$HEARTBEAT_MAX
  if [ "$(age_of "$STATE/.last-heartbeat")" -ge "$hb" ]; then
    # Triage: in always-on mode a heartbeat is benign unless the cheap fleet-scan
    # turns up a captain-relevant status the per-wake path missed. Absorb the
    # no-change case (advance the schedule and back off exactly as wake() would,
    # without exiting); the away-mode daemon, when present, owns triage and wants
    # every heartbeat.
    if afk_present; then
      fm_wake_append heartbeat heartbeat heartbeat || exit 1
      touch "$STATE/.last-heartbeat"
      wake "heartbeat"
    elif heartbeat_scan_finds_actionable; then
      # Backstop: a captain-relevant event the per-wake path absorbed by mistake.
      # Enqueue first, then record every status log surfaced through its end so the
      # next heartbeat does not re-fire it (enqueue-before-suppress preserved);
      # this wake sends firstmate to the whole fleet, so every log is read.
      fm_wake_append heartbeat heartbeat heartbeat || exit 1
      touch "$STATE/.last-heartbeat"
      mark_all_captain_relevant_surfaced || true
      wake "heartbeat"
    else
      if ! mark_all_captain_relevant_surfaced; then
        fm_wake_append heartbeat heartbeat heartbeat || exit 1
        touch "$STATE/.last-heartbeat"
        wake "heartbeat"
      fi
      touch "$STATE/.last-heartbeat"
      echo $(( $(cat "$STATE/.heartbeat-streak" 2>/dev/null || echo 0) + 1 )) > "$STATE/.heartbeat-streak"
      triage_log "absorbed heartbeat (no captain-relevant change)"
    fi
  fi

  # Terminal wait: a bounded native-event wait for push-capable homes (herdr),
  # else the blind poll sleep. See event_wait_or_sleep.
  event_wait_or_sleep
done
