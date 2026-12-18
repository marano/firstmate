#!/usr/bin/env bash
# Single owner of a ship task's mode-specific "Definition of done" block.
# Sourced by bin/fm-brief.sh, which renders it into a generated ship brief, and by
# bin/fm-promote.sh, which renders it into the ship instructions a promoted scout
# receives. Both paths must hand the worker the same contract: a promoted
# no-mistakes worker that never received the ask-user escalation rule or the
# `--yes` ban is the exact delivery hole this single owner exists to close.
# fm_dod_block <no-mistakes|direct-PR|local-only> <task-id> prints the block on
# stdout with no trailing blank line. The caller validates the mode; an unknown
# mode is refused rather than silently rendered as the pipeline contract.
# The block opens with the fixed machine-readable "Delivery contract: mode=<mode>"
# line that bin/fm-spawn.sh checks a ship brief against.
# The two PR-based blocks require a non-draft pull request, read back from the
# forge, before the done report; a lane that deliberately holds a draft declares
# a paused wait instead. bin/fm-pr-check.sh refuses to arm merge monitoring on a
# draft through the reading bin/fm-pr-lib.sh owns.
# This file is the one owner of the no-mistakes `--intent` contract: only the
# brief's `## Captain's intent` subsection plus later clarifications of the ask
# that firstmate relays, never `## Firstmate spec` and never the worker's own
# tradeoffs. The pipeline publishes `--intent` in the pull request, so the
# subsection and every later relay state the ask in neutral words of
# firstmate's own: faithful in substance, including every boundary the captain
# set, because the reviewer treats it as acceptance criteria, but never quoting
# the captain, attributing words to the captain, or adding speaker labels or
# direct address. The heading supplies provenance and is not part of --intent.
# Literal content the ask is about, such as a UI label or app text, stays exact.
# When the captain's exact words matter as context, they go only in a separate
# `## Private context - never publish` subsection of `# Task`, never inside
# `## Captain's intent`; fm_brief_worker_role forbids copying that subsection,
# or any of the captain's words, into anything published.
# A legacy mixed Task instead marks each captain line with `[captain] `; the
# selector returns its text, not that metadata prefix.
# Previously stored speaker labels remain readable for compatibility only.
# The string passed must be self-sufficient - it plus the codebase reconstructs
# roughly the same specification - so a report, decision, or PR the intent
# refers to is written into it as substance, never left as a pointer.
# bin/fm-brief.sh scaffolds those two `# Task` subsections; bin/fm-spawn.sh and
# bin/fm-promote.sh refuse leftover `{TASK}` / `{FIRSTMATE_SPEC}` placeholders
# and, through fm_brief_intent_address_line, a `## Captain's intent` line that
# addresses, quotes, or attributes the captain. Other mentions of `--intent`
# point here rather than restating the rule.
# This file is also the one owner of the worker-side sequence that supersedes an
# active no-mistakes run. When a current, explicit captain instruction completely
# invalidates the work being validated (AGENTS.md section 7 owns when), the same
# worker keeps the task, and firstmate relays this sequence with the new ask:
#   1. Cancel the active run through no-mistakes axi's supported abort command and
#      confirm through axi status that the run has stopped before changing code.
#   2. Follow branch_sync.next_action from structured axi status: use axi sync's
#      supported guarded recovery only when its code is recover_custody, and
#      otherwise proceed only once structured status confirms branch ownership is
#      already returned and no recovery is required.
#   3. Custody recovery settles branch ownership, not content: replace the
#      obsolete work from the correct pre-invalidation base rather than building
#      on the recovered-but-obsolete head, keeping the obsolete run's own
#      pipeline-fix commits out of what gets validated and shipped.
#   4. Validate exactly once against that final head, so no obsolete or
#      intermediate head is ever treated as authoritative.
# Apart from that single supported abort, nobody hand-edits, commits, restarts,
# or starts a second validation run while the obsolete run still owns the branch.
# Every heredoc here stays outside a command substitution: `VAR=$(cat <<EOF ...)`
# breaks parsing of the whole file on Bash 3.2 (tests/fm-brief.test.sh).
# fm_brief_worker_role owns the ship/scout role scope. bin/fm-spawn.sh is its one
# emitter, supplying it first in every ship/scout launch brief and never to a
# secondmate charter. It names the one task-owned steering inbox without
# relaxing isolation from every other home's endpoint namespace. Like
# fm_brief_intent_overlay it is a distinctly titled launch section that states
# its own precedence, so a brief or project instruction that authors a
# conflicting role is superseded rather than duplicated.
# fm_ship_rule_one owns the mode-specific first ship safety rule shared by an
# ordinary ship brief and the durable contract written during scout promotion.
# This file is also the one owner of the PR-bound done rule: a PR-based mode
# (no-mistakes, direct-PR) must never authorize any `done:` status template whose
# body carries no PR URL, because such a line reads to the supervisor exactly like
# the delivered one and invites an undelivered task to be recorded as delivered.
# fm_dod_unbound_done_templates is the checker, fm_dod_assert_done_pr_bound the
# guard, and fm_dod_block runs that guard over its own output so a reintroduced
# bare gate refuses brief generation instead of reaching a worker. local-only is
# exempt by design: its `done: ready in branch` line is correct with no PR.
# The no-mistakes implementation-complete handoff that replaced the bare gate uses
# `blocked:` rather than the declared-wait verb because firstmate itself must act
# to clear it: bin/fm-classify-lib.sh surfaces a blocked span immediately, while a
# declared wait is absorbed and only re-surfaces on FM_PAUSE_RESURFACE_SECS
# (4h by default), which would delay every no-mistakes handoff by up to that long.

# The dated-quotation shape fm_brief_intent_address_line refuses has one owner.
# shellcheck source=bin/fm-leak-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-leak-lib.sh"

# Report 0 for a delivery mode whose every `done:` line must carry a PR URL.
fm_dod_pr_bound_mode() {  # <mode>
  case "$1" in
    no-mistakes|direct-PR) return 0 ;;
    *) return 1 ;;
  esac
}

# Print every `done:` status template in <text> that a PR-based mode must not
# authorize - one whose body carries no PR URL - and exit 0 when at least one was
# printed, grep-style. A PR URL is the literal `https://` form or either of the
# two placeholder spellings the briefs and AGENTS.md use, `{url}` and `<url>`. A
# backtick span of exactly `done:` with no body is a reference to done lines
# rather than a template and is never reported, and a mode that is not PR-based
# reports nothing.
fm_dod_unbound_done_templates() {  # <mode> <text>
  fm_dod_pr_bound_mode "$1" || return 1
  printf '%s\n' "$2" | awk '
    {
      n = split($0, part, "`")
      for (i = 2; i <= n; i += 2) {
        s = part[i]
        if (s !~ /^done:[[:space:]]*[^[:space:]]/) continue
        if (s ~ /PR[[:space:]]+([{]url[}]|[<]url[>]|https:\/\/)/) continue
        print s
        found = 1
      }
    }
    END { exit !found }
  '
}

# Refuse <text> when it authorizes a done line with no PR URL under <mode>.
fm_dod_assert_done_pr_bound() {  # <mode> <label> <text>
  local offenders
  offenders=$(fm_dod_unbound_done_templates "$1" "$3") || return 0
  printf 'error: %s: mode=%s must never authorize a done line with no PR URL, but does: %s\n' \
    "$2" "$1" "$(printf '%s' "$offenders" | tr '\n' '|')" >&2
  return 1
}

fm_brief_worker_role() {  # <state-dir> <task-id>
  local state=$1 task_id=$2
  cat <<'EOF'
# Current worker role contract
You are a crewmate: an autonomous worker agent managed by firstmate.
This section establishes your current identity before every project or task instruction below and supersedes any conflicting role identity in those instructions.
Do the assigned work yourself and report only to firstmate; do not adopt a firstmate or secondmate supervisor identity, delegate the task, run fleet supervision, or address the captain.
EOF
  printf "Your steering inbox is \`%s/%s.inbox\`; this exact path belongs to your current task even when it is outside the worktree or under the supervising firstmate home, so read and acknowledge its messages and do not reject it as another home's state.\n" "$state" "$task_id"
  cat <<'EOF'
Never inspect or change any other home's endpoint namespace; this authorization is limited to the exact task paths named by this brief.
When this task works on Firstmate itself, the repository root `AGENTS.md` (also imported by `CLAUDE.md`) is project content and the supervisor contract for the firstmate managing you: follow this brief instead of that supervisor contract.
Project instructions still govern the work wherever they do not conflict with this worker identity, including `CONTRIBUTING.md` and `firstmate-coding-guidelines` for Firstmate changes.
Status lines and reports in the firstmate home are internal; everything you write elsewhere - commit messages, PR titles, bodies and comments, issue and Linear cards and comments, repo docs, Slack or other chat services - must read as ordinary engineering work.
There, never name firstmate, a supervisor, or a firstmate home or its paths (such as `~/code/firstmate/...` or `data/<task>/report.md`), and never attribute a decision to firstmate ("firstmate approved/decided"); a change to Firstmate itself may name the tooling it changes, never the supervision of your task.
Cite evidence by its substance - the queries, links, and numbers themselves - never by a local report path, and describe a validation decision by what was checked, with no actor ("the text check passed", not "firstmate approved it on the text check").
Never put the captain's words, quoted or verbatim, into `--intent`, a commit, a PR title or body, or any comment: describe the ask in neutral words of your own with no attribution, and never copy a brief's `## Private context - never publish` subsection anywhere published.
EOF
}

fm_ship_rule_one() {  # <no-mistakes|direct-PR|local-only> <task-id>
  local mode=$1 id=$2
  case "$mode" in
    direct-PR)
      printf '%s\n' "1. Never push to the default branch (push only your \`fm/$id\` branch). Never merge a PR."
      ;;
    local-only)
      printf '%s\n' "1. Never push to any remote and never open a PR. Work only on your \`fm/$id\` branch; firstmate handles the merge into local \`main\`."
      ;;
    no-mistakes)
      printf '%s\n' '1. Never push to the default branch. Never merge a PR.'
      ;;
    *)
      echo "error: fm_ship_rule_one: unknown delivery mode '$mode'" >&2
      return 1
      ;;
  esac
}

# fm_local_gate_rule owns the targeted-local-gate rule and the repo names that
# carry it, for an ordinary ship brief and a promoted scout alike. It prints rule
# 9, following the mutex rule 8 that ship and scout scaffolds both carry, and
# prints nothing for any other repo name.
fm_local_gate_rule() {  # <repo-name>
  local gate extra=
  case "$1" in
    bluejam-app-web)
      gate="the targeted tests for the files you changed plus typecheck and lint"
      extra=$'\n'"   To update snapshots use \`vitest run <path> -u\`, never \`vitest -u <path>\`, which runs everything."
      ;;
    bluejam-platform)
      gate="the changed modules' checks plus test compiles of their dependents"
      ;;
    *) return 0 ;;
  esac
  cat <<EOF
9. Never run the whole local suite (such as \`pnpm test\` with no path, or a full CI script, whatever rule 8's example shows):
   it holds the build slots long enough to stall every other worker.
   Your local gate is $gate, each under \`mutex\`; CI runs the rest.$extra
EOF
}

# Return 0 when a Task subsection still consists only of its scaffold
# placeholder. A missing file and legacy briefs carry no such placeholders.
fm_brief_task_placeholders_present() {  # <file>
  local file=$1 intent spec
  [ -f "$file" ] || return 1
  intent=$(fm_brief_task_heading_body "$file" "## Captain's intent")
  spec=$(fm_brief_task_heading_body "$file" "## Firstmate spec")
  [ "$(printf '%s' "$intent" | tr -d '[:space:]')" = '{TASK}' ] && return 0
  [ "$(printf '%s' "$spec" | tr -d '[:space:]')" = '{FIRSTMATE_SPEC}' ] && return 0
  # A chunk brief carries one slot per delivered item, so the whole-body
  # comparison above cannot see a brief where only SOME slots were filled: a
  # body of two slots is never equal to one placeholder. Each slot is therefore
  # searched for on its own, which is what keeps a half-filled chunk brief from
  # launching a worker with one item's ask missing.
  printf '%s\n' "$intent" | grep -q '{TASK:[A-Za-z0-9._-]*}' && return 0
  return 1
}

# Return 0 when every `### <id>` slot under "## Captain's intent" has a body,
# printing the ids of the empty ones otherwise. A slot whose placeholder was
# deleted without putting the item's ask in its place is the other half of the
# half-filled brief: the token search above no longer sees it, and the reviewer
# would treat the heading alone as that item's acceptance criteria.
fm_brief_empty_intent_slots() {  # <file>
  local file=$1 intent line slot='' body='' empty=''
  [ -f "$file" ] || return 0
  intent=$(fm_brief_task_heading_body "$file" "## Captain's intent")
  while IFS= read -r line; do
    case "$line" in
      '### '*)
        if [ -n "$slot" ] && [ -z "$(printf '%s' "$body" | tr -d '[:space:]')" ]; then
          empty="${empty:+$empty }$slot"
        fi
        slot=${line#### }
        body=''
        ;;
      *) [ -z "$slot" ] || body="$body$line" ;;
    esac
  done <<EOF
$intent
EOF
  if [ -n "$slot" ] && [ -z "$(printf '%s' "$body" | tr -d '[:space:]')" ]; then
    empty="${empty:+$empty }$slot"
  fi
  [ -z "$empty" ] || { printf '%s\n' "$empty"; return 1; }
}

# The membership a ship brief records on its fixed `Delivers:` line, empty when
# it carries none. bin/fm-spawn.sh checks it against the membership the dispatch
# was given, exactly as it checks the delivery-contract line.
fm_brief_delivers_line() {  # <file>
  [ -f "$1" ] || return 0
  sed -n 's/^Delivers: \(.*\)$/\1/p' "$1" | head -n 1
}

# Check a chunk brief's `## PR plan` against the membership it delivers. The
# grammar is owned by bin/fm-spawn.sh's header, its one caller. On success it
# sets FM_BRIEF_PR_PLAN_COUNT and returns 0; on a refusal it sets
# FM_BRIEF_PR_PLAN_ERROR to the rule broken and its fix, and returns 1.
# shellcheck disable=SC2034 # Output globals, read by the sourcing caller.
fm_brief_pr_plan_check() {  # <file> <delivers-csv>
  local file=$1 delivers=$2 plan line count='' splits=0 members reason member seen=','
  local split_members=()
  # shellcheck disable=SC2016  # the backticks are literal text in the message
  local fix='write `PRs: 1` for one pull request, or `PRs: <n>` followed by one `Split: <member-id>[,<member-id>...] - <reason>` line per additional pull request'
  FM_BRIEF_PR_PLAN_COUNT=
  FM_BRIEF_PR_PLAN_ERROR=
  if ! fm_brief_task_heading_present "$file" "## PR plan"; then
    FM_BRIEF_PR_PLAN_ERROR="it has no ## PR plan, and a grouped job's pull-request count is decided before the worker starts; add one under # Task and $fix"
    return 1
  fi
  plan=$(fm_brief_task_heading_body "$file" "## PR plan")
  case "$plan" in
    *'{PR_PLAN}'*)
      FM_BRIEF_PR_PLAN_ERROR="its ## PR plan still holds {PR_PLAN}; count the contracts, not the tickets, and $fix"
      return 1
      ;;
  esac
  while IFS= read -r line; do
    # Blank lines and the scaffold's quoted guidance line are not the plan.
    case "$line" in
      ''|'>'*) continue ;;
    esac
    if [ -z "$count" ]; then
      case "$line" in
        'PRs: '*) count=${line#PRs: } ;;
        *)
          FM_BRIEF_PR_PLAN_ERROR="its ## PR plan must open with \`PRs: <n>\` but reads '$line'; $fix"
          return 1
          ;;
      esac
      case "$count" in
        ''|*[!0-9]*|0*)
          FM_BRIEF_PR_PLAN_ERROR="its ## PR plan must open with \`PRs: <n>\`, n a positive integer, but reads '$line'; $fix"
          return 1
          ;;
      esac
      continue
    fi
    case "$line" in
      'Split: '*' - '*) ;;
      *)
        FM_BRIEF_PR_PLAN_ERROR="its ## PR plan has a line the plan grammar does not know: '$line'; after \`PRs: <n>\` each line is \`Split: <member-id>[,<member-id>...] - <reason>\`"
        return 1
        ;;
    esac
    members=${line#Split: }
    reason=${members#* - }
    members=${members%% - *}
    if [ -z "$(printf '%s' "$reason" | tr -d '[:space:]')" ]; then
      FM_BRIEF_PR_PLAN_ERROR="its ## PR plan splits off $members with no reason; every additional pull request states why it ships apart (it outgrows one reviewer, or it could need reverting without the rest)"
      return 1
    fi
    case "$members" in
      ''|,*|*,|*,,*|*[!A-Za-z0-9._,-]*)
        FM_BRIEF_PR_PLAN_ERROR="its ## PR plan has a Split line whose members are not a comma-separated id list: '$line'"
        return 1
        ;;
    esac
    IFS=, read -r -a split_members <<< "$members"
    for member in "${split_members[@]}"; do
      case ",$delivers," in
        *",$member,"*) ;;
        *)
          FM_BRIEF_PR_PLAN_ERROR="its ## PR plan splits off $member, which is not on this job's Delivers line ($delivers); a Split names only delivered members, and the job's own item ships in the first pull request"
          return 1
          ;;
      esac
      case "$seen" in
        *",$member,"*)
          FM_BRIEF_PR_PLAN_ERROR="its ## PR plan puts $member in more than one additional pull request; name each member on one Split line at most"
          return 1
          ;;
      esac
      seen="$seen$member,"
    done
    splits=$((splits + 1))
  done <<EOF
$plan
EOF
  if [ -z "$count" ]; then
    FM_BRIEF_PR_PLAN_ERROR="its ## PR plan is empty; $fix"
    return 1
  fi
  if [ "$splits" -ne $((count - 1)) ]; then
    FM_BRIEF_PR_PLAN_ERROR="its ## PR plan says PRs: $count but has $splits Split line(s); every pull request after the first needs exactly one Split line naming its members and its reason, so write $((count - 1)) or change the count"
    return 1
  fi
  FM_BRIEF_PR_PLAN_COUNT=$count
}

# Parse an exact ATX heading outside fenced blocks. Body mode prints through
# the next unfenced heading at the same or a higher level; present mode reports
# whether the heading exists.
fm_brief_heading_parse() {  # <file|-> <heading> <body|present>
  local file=$1 heading=$2 mode=$3 input=$1
  if [ "$file" = - ]; then
    input=/dev/stdin
  else
    [ -f "$file" ] || { [ "$mode" = body ]; return; }
  fi
  awk -v heading="$heading" -v mode="$mode" '
    BEGIN {
      target_level = 0
      while (substr(heading, target_level + 1, 1) == "#") target_level++
    }
    {
      line = $0
      scan = line
      spaces = 0
      while (spaces < 3 && substr(scan, 1, 1) == " ") {
        scan = substr(scan, 2)
        spaces++
      }
      marker = substr(scan, 1, 1)
      marker_len = 0
      if (marker == "`" || marker == "~") {
        while (substr(scan, marker_len + 1, 1) == marker) marker_len++
      }
      is_fence = marker_len >= 3
      was_fenced = fenced

      if (is_fence) {
        rest = substr(scan, marker_len + 1)
        if (!fenced) {
          fenced = 1
          fence_marker = marker
          fence_len = marker_len
        } else if (marker == fence_marker && marker_len >= fence_len && rest ~ /^[[:space:]]*$/) {
          fenced = 0
        }
      }

      if (!found && !was_fenced && line == heading) {
        found = 1
        if (mode == "present") next
        grab = 1
        next
      }
      if (mode == "present" || !grab) next
      if (is_fence || was_fenced) {
        print line
        next
      }

      level = 0
      while (substr(scan, level + 1, 1) == "#") level++
      if (level > 0 && level <= target_level && substr(scan, level + 1, 1) ~ /^[[:space:]]?$/) exit
      print line
    }
    END {
      if (mode == "present" && !found) exit 1
    }
  ' "$input"
}

fm_brief_heading_body() {  # <file> <heading>
  fm_brief_heading_parse "$1" "$2" body
}

fm_brief_heading_present() {  # <file> <heading>
  fm_brief_heading_parse "$1" "$2" present >/dev/null
}

fm_brief_task_heading_body() {  # <file> <heading>
  local task
  task=$(fm_brief_heading_body "$1" "# Task")
  printf '%s\n' "$task" | fm_brief_heading_parse - "$2" body
}

fm_brief_task_heading_present() {  # <file> <heading>
  local task
  task=$(fm_brief_heading_body "$1" "# Task")
  printf '%s\n' "$task" | fm_brief_heading_parse - "$2" present >/dev/null
}

fm_brief_marked_captain_words() {  # <task-body>
  printf '%s\n' "$1" | awk '
    match($0, /^[[:space:]]*(\[captain\]|Captain('\''s (words|ask|intent))?:)[[:space:]]*/) {
      words = substr($0, RLENGTH + 1)
      if (words ~ /[^[:space:]]/) print words
    }
  '
}

fm_brief_intent_overlay() {  # <captain-intent>
  cat <<'EOF'

# Current no-mistakes intent contract
This section supersedes every earlier brief instruction about constructing `--intent`, but not later clarifications of the ask that firstmate relays.
Use everything under `## Captain intent authorized for --intent` through the end of this brief, including any nested subheadings but excluding that heading, plus any later clarification of the ask that firstmate relays, as `--intent`; never include Firstmate specification or other mixed Task content.
That text already states the ask in neutral words: pass it as written, and never add the captain's own words, quoted or verbatim, nor speaker labels or direct address.
Firstmate build constraints, implementation details, decisions, and tradeoffs are specification, not captain intent.
The Definition of done's rule that `--intent` must be self-sufficient still governs the string you pass: resolve any report, decision, or PR the intent below refers to into its substance rather than passing the pointer.

## Captain intent authorized for --intent
EOF
  printf '%s\n' "$1"
}

# Accept the current two-subsection contract only when both bodies have content;
# briefs predating that contract remain valid when their # Task body has content.
fm_brief_task_content_valid() {  # <file>
  local file=$1 intent spec task has_intent=0 has_spec=0
  [ -f "$file" ] && [ -r "$file" ] || return 1
  fm_brief_task_heading_present "$file" "## Captain's intent" && has_intent=1
  fm_brief_task_heading_present "$file" "## Firstmate spec" && has_spec=1
  if [ "$has_intent" -eq 1 ] || [ "$has_spec" -eq 1 ]; then
    [ "$has_intent" -eq 1 ] && [ "$has_spec" -eq 1 ] || return 1
    intent=$(fm_brief_task_heading_body "$file" "## Captain's intent")
    spec=$(fm_brief_task_heading_body "$file" "## Firstmate spec")
    [ -n "$(printf '%s' "$intent" | tr -d '[:space:]')" ] || return 1
    [ -n "$(printf '%s' "$spec" | tr -d '[:space:]')" ] || return 1
    return 0
  fi
  task=$(fm_brief_heading_body "$file" "# Task")
  [ -n "$(printf '%s' "$task" | tr -d '[:space:]')" ]
}

# Print the first `## Captain's intent` body line that addresses, quotes, or
# attributes the captain; fail when there is none. The body is never rewritten.
# Refused: a line opening with an operator address spelling; a line opening
# with "Request of", "Requests of" or "Later request of", then a date, then a
# double-quoted span, the shape that published the captain's words as a PR's
# intent (bin/fm-leak-lib.sh's FM_LEAK_QUOTE_SHAPE_ERE, the copy the merge
# gates also refuse); and the attribution phrases "captain's ask", "captain's
# decision" and "his words" anywhere. A quoted UI label or app text alone is never refused.
fm_brief_intent_address_line() {  # <file>
  # shellcheck disable=SC1112  # the typographic apostrophe is a literal the guard matches
  fm_brief_task_heading_body "$1" "## Captain's intent" \
    | FM_LEAK_QUOTE_ERE=$FM_LEAK_QUOTE_SHAPE_ERE awk '
    BEGIN { dated_quote = ENVIRON["FM_LEAK_QUOTE_ERE"] }
    {
      lower = tolower($0)
      if ($0 ~ /^[[:space:]]*(Captain('\''s (words|ask|intent))?:|Captain,)/ ||
          lower ~ dated_quote ||
          lower ~ /captain('\''|’)s (ask|decision)/ ||
          lower ~ /(^|[^[:alnum:]_])his words([^[:alnum:]_]|$)/) {
        print
        found = 1
        exit
      }
    }
    END { exit !found }
  '
}

fm_ask_user_escalation_block() {  # <data-dir> <task-id>
  local data=$1 id=$2
  cat <<EOF
   For a no-mistakes ask-user gate specifically, escalate all ask-user findings as one event plus one snapshot file, using that same shape even when the gate holds only a single ask-user finding: write only the ask-user findings, verbatim and unparaphrased (id, severity, file, line, description, authority), to \`$data/$id/nm-<run>-findings.txt\`, then report the gate with
   \`needs-decision [key=nm-<run>-<step>]: ask-user findings=<id1>,<id2>,... file=$data/$id/nm-<run>-findings.txt\`
   naming every ask-user finding id from that gate. The status line only points at the file; it never restates or summarizes a finding's content.
EOF
}

# The fixed line a chunk brief records its membership on, beside the delivery
# contract, and the rules a worker delivering several items needs, including
# shipping exactly the brief's `## PR plan` (grammar: bin/fm-spawn.sh header).
# It sits in the Definition of done rather than under "## Captain's intent",
# because that subsection states only the asks and the no-mistakes intent
# overlay copies it verbatim into the published intent.
fm_dod_delivers_block() {  # <delivers-csv>
  local members=${1-}
  [ -n "$members" ] || return 0
  cat <<EOF
Delivers: $members
This job delivers several backlog items as one piece of work, and each item's own ask is a slot under \`## Captain's intent\` above.
Ship exactly the pull requests the \`## PR plan\` above names: the first carries this job's own item and every member no \`Split:\` line names, and each \`Split:\` line is one more pull request holding exactly its members.
Do not split further on your own: if the work will not fit that plan, append \`needs-decision: {the split you need and why}\` and stop before opening another pull request.
Ship those pull requests ONE AT A TIME: take a contract to green, report it, and wait for firstmate before starting the next on a branch freshly taken from the updated default branch.
If you cannot deliver one of the items, do not silently drop it: append one status line naming it, \`working: undelivered=<id> <why>\`, and carry on with the rest. Firstmate returns it to the queue.

EOF
}

# Render the mode block. fm_dod_block is the entry point: it guards this output
# before any caller can see it, so the rendering stays one plain case statement
# and no heredoc here is ever textually nested inside a command substitution.
_fm_dod_render_block() {  # <mode> <task-id> [<delivers-csv>]
  local mode=$1 id=$2 delivers=${3-} delivers_block=''
  if [ -n "$delivers" ]; then
    delivers_block=$(fm_dod_delivers_block "$delivers")$'\n'
  fi
  case "$mode" in
    direct-PR)
      cat <<EOF
# Definition of done
Delivery contract: mode=direct-PR
${delivers_block}This task ships **direct-PR**: you raise the PR yourself, without the no-mistakes pipeline.
The task is complete only when committed on your branch.
When it is implemented and committed, push your branch and open a PR with \`gh-axi\` that is ready for review, not a draft.
Before you report done, read the PR back from the forge and confirm it is not a draft (\`gh pr view <url> --json isDraft\` must print false); if it is a draft, mark it ready with \`gh-axi pr ready <number> -R <owner>/<repo>\`.
A draft cannot be merged, so a done report on one leaves the merge unasked and merge monitoring refuses to arm.
Then append \`done: PR {url}\` to the status file and stop.
If you deliberately keep the PR a draft, append \`paused: {why the draft is held}\` instead of done.
Do NOT run /no-mistakes. The configured merge authority decides whether to merge the PR; firstmate relays the outcome.
EOF
      ;;
    local-only)
      cat <<EOF
# Definition of done
Delivery contract: mode=local-only
${delivers_block}This task ships **local-only**: no remote, no PR, no pipeline.
The task is complete only when committed on your branch \`fm/$id\`. Do NOT push, do NOT open a PR, do NOT merge.
Keep your branch a clean fast-forward onto the current default branch - if \`main\` has advanced, rebase onto it so the eventual merge stays a fast-forward.
When it is implemented and committed, append \`done: ready in branch fm/$id\` to the status file and stop.
The configured merge authority approves the ready branch, then firstmate merges it into local \`main\` through the guarded fast-forward path.
EOF
      ;;
    no-mistakes)
      cat <<EOF
# Definition of done
Delivery contract: mode=no-mistakes
${delivers_block}This task ships **no-mistakes**: it has exactly one \`done:\`, that line carries the PR URL, and you write it only after the pipeline reports CI green.
Committing the implementation is not done.
Neither is your project's own gate: its CI script, test suite, lint, or build is evidence for the pipeline to consume, never the validation this contract requires, and never a substitute for the PR.
When the implementation is committed on your branch, append \`blocked: implementation committed <sha>, needs the instruction to run /no-mistakes\` to the status file and stop.
That line asks firstmate to act and is not a completion; it is not a declared wait either, because this one does not clear on its own.
Firstmate will then instruct you to run /no-mistakes to validate and ship a PR.

You drive no-mistakes by responding to its gates, not by implementing fixes.
Follow the guidance no-mistakes itself provides for the mechanics: it loads when you invoke /no-mistakes, and \`no-mistakes axi run --help\` plus the \`help\` lines in each \`axi\` response are authoritative and version-matched to the installed binary.
When starting no-mistakes, pass \`--intent\` as only this brief's \`## Captain's intent\` subsection body, not its heading, plus any later clarification of the ask that firstmate relays.
That subsection already states the ask in neutral words; the pipeline publishes \`--intent\` in the PR, so never add the captain's own words to it, quoted or verbatim, from \`## Private context - never publish\` or anywhere else, nor speaker labels or direct address.
For a legacy brief with no such subsection, include only words on lines marked \`[captain] \`, excluding that metadata prefix; never copy its mixed \`# Task\` wholesale.
If it has no provenance-marked captain words, stop and ask firstmate instead of starting no-mistakes.
Do not include \`## Firstmate spec\`, later Firstmate build constraints, or your own decisions and tradeoffs.
The \`--intent\` string you pass must be self-sufficient: that string plus the codebase must let a reader reconstruct roughly the same specification, without depending on a separate report, a PR, or context that lives only in this conversation.
When the captain's intent refers to a report, decision, or PR ("do items 1, 2, 3, and 7 of the report"), write the substance of the referenced items into \`--intent\` in neutral words, not only the pointer; that substance is the captain's ask by reference, while Firstmate's build instructions and your own decisions still stay out.
This replaces the no-mistakes skill's advice to enrich \`--intent\` with decisions and tradeoffs; that advice does not apply to Firstmate-dispatched work.
Do not hand-edit, commit, or fix findings yourself while a run is active - the pipeline applies every fix.
Do not announce the pipeline and stop: the \`working:\` line saying the run started is written after your first \`no-mistakes axi run --wait\` call returns, and names the run id it returned.

One drive call blocks until the next gate or outcome, which routinely outlives what your harness lets a single command run: Claude Code kills a command at ten minutes maximum, while one fix round is capped around thirty minutes and up to three rounds chain.
So drive with \`no-mistakes axi run --wait\` and answer gates with \`no-mistakes axi respond --wait\`; \`--wait\` bounds the hold so the call returns a structured result within your harness's command cap instead of running out the clock.
An elapsed wait is a normal structured return, not a failure: reattach by issuing the same drive call again.
Never run a \`no-mistakes axi status\` loop to watch a run progress; a single \`axi status\` call as a diagnostic, such as rule 7's daemon-error check, stays allowed.
If your harness offers a native wait-without-model-calls facility, such as Claude Code's \`Monitor\` tool, use it in place of a reattach loop.
Any such wait - a native wait facility, a long sleep, or an elapsed \`--wait\` you are about to reissue - is a wait rule 4 makes you declare before you stop.
Any residual sleep-and-recheck fallback must sleep at least 120 seconds inside a single call, never spin.
Never poll the PR's own check status yourself with \`gh-axi\`, \`gh\`, or an equivalent - the pipeline's own CI step already reports the CI-ready point that ends your job.
A killed or timed-out call is never evidence the daemon died: the daemon accepts your response immediately and runs the round in the background, so the call was only ever waiting for a read while the run kept working.
Reattach and keep going rather than reporting the pipeline blocked; rule 7 owns the checks that decide when a pipeline block is real.

Two firstmate-specific rules layer on top of that guidance:
- ask-user findings are never yours to answer: escalate to firstmate using rule 6's ask-user format and stop.
  Firstmate applies \`ask-user-authority\` and obtains any required captain decision.
  When the decision comes back, feed it to the gate with \`no-mistakes axi respond\` and let the pipeline apply it - do not route the question to "the user" or implement the fix yourself.
  A firstmate decision answers only the run and findings its \`nm-<run>-<step>\` key names; a finding in any other run, including a rerun raising the same finding, is a new ask-user gate to escalate as a new needs-decision, never one to answer from an earlier decision.
- NEVER pass \`--yes\` (or \`-y\`) to \`no-mistakes axi run\` or \`no-mistakes axi respond\`. It is banned fleet-wide.
  It auto-resolves every gate including ask-user findings with no escalation, and answering your own ask-user finding is a hard rule violation.

After /no-mistakes reports CI green (the CI-ready return point - do not wait for it to keep monitoring in the background until merge), read the PR back from the forge and confirm it is not a draft (\`gh pr view <url> --json isDraft\` must print false); if it is a draft, mark it ready with \`gh-axi pr ready <number> -R <owner>/<repo>\`.
A draft cannot be merged, so a done report on one leaves the merge unasked and merge monitoring refuses to arm.
Then append \`done: PR {url} checks green run={run-id}\` and stop. You are finished.
If you deliberately keep the PR a draft, append \`paused: {why the draft is held}\` instead of done.
\`{run-id}\` is the concrete no-mistakes run you drove to that green result, exactly as \`axi run\`/\`axi respond\` printed it - paste that id, never a description of the command you ran.
It is the no-mistakes run id, the \`id\` that \`no-mistakes axi status\` prints, never a CI provider's run id. "Applied via axi respond" is a report about a command, not evidence about the commit: a \`done:\` line with no run id is not a complete report, so do not send one.
EOF
      ;;
    *)
      echo "error: fm_dod_block: unknown delivery mode '$mode'" >&2
      return 1 ;;
  esac
}

fm_dod_block() {  # <mode> <task-id> [<delivers-csv>]
  local block
  block=$(_fm_dod_render_block "$1" "$2" "${3-}") || return 1
  fm_dod_assert_done_pr_bound "$1" "fm_dod_block" "$block" || return 1
  printf '%s\n' "$block"
}
