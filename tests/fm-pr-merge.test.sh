#!/usr/bin/env bash
# Tests for bin/fm-pr-merge.sh: the one path firstmate uses to merge a task's
# PR, which must record pr= and any available pr_head= into the task's meta so
# fm-teardown.sh's landed-check has a PR reference to verify against, even on
# repos with no PR CI where the usual "checks green" fm-pr-check.sh trigger
# never fires.
#
# The test_* functions below name the covered merge, refusal, live-head,
# away-authority, outcome-publication, recovery, and Linear-board behavior
# directly. The board's own contract and its dispatch half live in
# tests/fm-linear-board.test.sh; what belongs here is only that a PROVEN merge
# advances the card, that an already-completed card is left alone, and that a
# board failure never touches the merge's own outcome.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_git_identity fmtest fmtest@example.invalid

PR_MERGE="$ROOT/bin/fm-pr-merge.sh"
TMP_ROOT=$(fm_test_tmproot fm-pr-merge-tests)
BASE_PATH=$PATH

# The GitLab fixture. A placeholder host that resolves nowhere, and a namespace
# deeper than one group, because a GitLab project has no owner/repository pair.
MR_HOST=gitlab.example
MR_PATH=group/subgroup/project
MR_PROJECT_URL="https://$MR_HOST/$MR_PATH"
MR_URL="$MR_PROJECT_URL/-/merge_requests/7"
MR_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
MR_STALE_HEAD=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

JQ_BIN=$(command -v jq) || fail "these tests read glab's JSON with the real jq, which was not found"
REAL_MV=$(command -v mv) || fail "these tests need mv to simulate a failed poll publish"

# The run every case's task records in its status log, and which the mock
# no-mistakes below reports as a passing run at the pull request's live head
# unless the case says otherwise.
NM_DEFAULT_RUN=01TESTPASSEDRUN
NM_RECORD="$TMP_ROOT/nm-record"

# nm-record <id> <branch> <head-sha> <pr-url> [<step>=<status>|<step>=- ...]:
# one run record in the shape `no-mistakes axi status --run <id>` prints, with
# every step completed except ci, which is still monitoring the pull request.
# A <step>=<status> override replaces that step's status and <step>=- drops its
# row. Shared by the mock and by the cases that write their own records.
cat > "$NM_RECORD" <<'SH'
#!/usr/bin/env bash
id=$1 branch=$2 head=$3 pr=$4
shift 4
printf 'run:\n  id: "%s"\n  branch: %s\n  status: running\n  head: %s\n  head_sha: %s\n  pr: "%s"\n  findings: none\n' \
  "$id" "$branch" "${head:0:8}" "$head" "$pr"
printf '  steps[9]{step,status,findings,duration_ms}:\n'
for step in intent rebase review test document lint push pr ci; do
  status=completed
  [ "$step" = ci ] && status=running
  for kv in "$@"; do
    [ "${kv%%=*}" = "$step" ] && status=${kv#*=}
  done
  [ "$status" = - ] || printf '    %s,%s,0,1\n' "$step" "$status"
done
SH
chmod +x "$NM_RECORD"

# The mock no-mistakes for one case: answers `axi status --run <id>` from the
# case's nm-run-<id> file, and for the default run with a passing record at the
# live head of whichever pull request the task has recorded, unless the case
# marks that default absent. `axi status` with no run answers for the run named
# in the case's nm-local-run file, or with nothing, unless the case supplies
# nm-other-branch-status - the real CLI's shape when the local copy sits on a
# branch with no run of its own, printed verbatim instead. Every call is logged.
add_nm_mock() {
  local case_dir=$1
  cat > "$case_dir/fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
dir=$FM_TEST_NM_DIR
printf '%s|%s\n' "$PWD" "$*" >> "$dir/nm.log"
[ "${1:-} ${2:-}" = "axi status" ] || exit 0
if [ "${3:-}" = --run ]; then
  run=${4:-}
else
  if [ -f "$dir/nm-other-branch-status" ]; then
    cat "$dir/nm-other-branch-status"
    exit 0
  fi
  [ -f "$dir/nm-local-run" ] || exit 0
  run=$(cat "$dir/nm-local-run")
fi
if [ -f "$dir/nm-run-$run" ]; then
  cat "$dir/nm-run-$run"
  exit 0
fi
if [ "$run" = "$FM_TEST_NM_DEFAULT_RUN" ] && [ ! -e "$dir/nm-default-absent" ]; then
  pr=$(grep -h '^pr=' "$FM_STATE_OVERRIDE"/*.meta 2>/dev/null | tail -1 | cut -d= -f2-)
  case "$pr" in
    */-/merge_requests/*) head=$(jq -r .sha "$FM_TEST_GLAB_JSON") ;;
    *) head=$(cat "$FM_TEST_GH_HEAD") ;;
  esac
  exec "$FM_TEST_NM_RECORD" "$run" fm/example-branch "$head" "$pr"
fi
printf 'error: "run \\"%s\\" not found"\n' "$run" >&2
exit 1
SH
  chmod +x "$case_dir/fakebin/no-mistakes"
}

# write_nm_run <case_dir> <id> <branch> <head-sha> <pr-url> [overrides...]:
# a run record the mock serves for <id>, overriding any default.
write_nm_run() {
  local case_dir=$1 id=$2
  shift 2
  "$NM_RECORD" "$id" "$@" > "$case_dir/nm-run-$id"
}

# Build a fresh sandbox for one test case: a state dir with task metadata and a
# directory for its forge-command mocks. Echoes the case directory.
make_case() {
  local name=$1 case_dir fakebin
  case_dir="$TMP_ROOT/$name"
  fakebin="$case_dir/fakebin"
  mkdir -p "$case_dir/state" "$case_dir/home/data" "$case_dir/home/config" "$fakebin"
  cp "$ROOT/.tasks.toml" "$case_dir/home/.tasks.toml"
  printf '%s\n' '## In flight' '' '## Queued' '' '## Done' \
    > "$case_dir/home/data/backlog.md"
  fm_write_meta "$case_dir/state/task-x1.meta" \
    "window=fm-task-x1" \
    "worktree=$case_dir/wt" \
    "project=$case_dir/project" \
    "kind=ship" \
    "mode=no-mistakes"
  printf 'done: PR https://github.com/example/repo/pull/1 checks green run=%s\n' \
    "$NM_DEFAULT_RUN" > "$case_dir/state/task-x1.status"
  add_nm_mock "$case_dir"
  printf '%s\n' \
    'state=MERGED' \
    'merged=true' \
    'queued=false' \
    'base=main' > "$case_dir/github-outcome"
  : > "$case_dir/github-rules"
  : > "$case_dir/gh.log"
  # No worktree/project on disk; fm-pr-check.sh tolerates a worktree it cannot
  # stat and simply skips the pr_head lookup via `gh` in that case, so give it
  # one that resolves for cases that want pr_head recorded.
  printf '%s\n' "$case_dir"
}

# The head branch name every GitHub fixture below carries, so the branch
# deletion tests have a concrete, realistic name to assert against without
# every existing fixture builder call site having to name one.
GH_TEST_HEAD_BRANCH=fm/example-branch

# The merge commit every merged GitHub fixture reports, which keys the base
# branch CI watch a confirmed merge arms.
GH_TEST_MERGE_COMMIT=c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00

# Live GitHub JSON for the pre-merge verify, plus gh-axi for the
# post-merge fallback view. Merge itself is `gh pr merge --match-head-commit`.
# Args: case_dir head_sha
write_github_live_json() {
  local case_dir=$1 head=$2
  printf '%s\n' "$head" > "$case_dir/github-head"
  cat > "$case_dir/github-view.json" <<JSON
{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"$head","headRefName":"$GH_TEST_HEAD_BRANCH","isCrossRepository":false,"baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","name":"ci","status":"COMPLETED","conclusion":"SUCCESS"}]}
JSON
}

write_github_red_json() {
  local case_dir=$1 head=$2 name=$3
  printf '%s\n' "$head" > "$case_dir/github-head"
  cat > "$case_dir/github-view.json" <<JSON
{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"$head","headRefName":"$GH_TEST_HEAD_BRANCH","isCrossRepository":false,"baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","name":"$name","status":"COMPLETED","conclusion":"FAILURE"}]}
JSON
}

# One CheckRun rollup entry the way GitHub reports it. A conclusion or timestamp
# of "-" is emitted as JSON null. Args: name status conclusion [startedAt]
# [completedAt]
check_run() {
  local name=$1 status=$2 conclusion=$3 started=${4:--} completed=${5:-${4:--}}
  local conclusion_json='null' started_json='null' completed_json='null'
  [ "$conclusion" = - ] || conclusion_json="\"$conclusion\""
  [ "$started" = - ] || started_json="\"$started\""
  [ "$completed" = - ] || completed_json="\"$completed\""
  printf '{"__typename":"CheckRun","name":"%s","status":"%s","conclusion":%s,"startedAt":%s,"completedAt":%s}' \
    "$name" "$status" "$conclusion_json" "$started_json" "$completed_json"
}

status_context() {
  local name=$1 state=$2
  printf '{"__typename":"StatusContext","context":"%s","state":"%s"}' "$name" "$state"
}

# Live GitHub JSON whose rollup holds the given entries verbatim, so a test can
# put several runs of one check name at the same head the way GitHub does after
# it cancels a pull request's in-flight run and re-triggers it. mergeStateStatus
# stays CLEAN because that is what GitHub reports for exactly this case.
# Args: case_dir head_sha <rollup-entry-json>...
write_github_rollup_json() {
  local case_dir=$1 head=$2 entry rollup=''
  shift 2
  for entry in "$@"; do
    rollup="${rollup:+$rollup,}$entry"
  done
  printf '%s\n' "$head" > "$case_dir/github-head"
  cat > "$case_dir/github-view.json" <<JSON
{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"$head","headRefName":"$GH_TEST_HEAD_BRANCH","isCrossRepository":false,"baseRefName":"main","statusCheckRollup":[$rollup]}
JSON
}

assert_logged_gh_merge() {
  local case_dir=$1 number=$2 repo=$3 head line extra=
  shift 3
  head=$(cat "$case_dir/github-head")
  [ "$#" -eq 0 ] || extra=" $*"
  line="pr merge $number --repo $repo --match-head-commit $head$extra"
  grep -qxF "$line" "$case_dir/gh.log" \
    || fail "expected gh merge line: $line"$'\n'"got: $(grep '^pr merge ' "$case_dir/gh.log" || true)"
}

add_gh_mocks() {
  local case_dir=$1 head=$2
  write_github_live_json "$case_dir" "$head"
  cat > "$case_dir/fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_GH_AXI_LOG"
case "${1:-} ${2:-}" in
  "pr view")
    [ "$#" -eq 5 ] && [ "${4:-}" = --repo ] || exit 2
    printf 'pull_request:\n  number: %s\n  state: %s\n' "$3" "${FM_TEST_GH_MERGE_STATE:-merged}"
    ;;
esac
exit 0
SH
  cat > "$case_dir/fakebin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_GH_LOG"
# The leak check's reads answer from the case's leak-* files, or as a clean
# pull request whose one commit is the live head.
leak_dir=$(dirname "$FM_TEST_GH_LOG")
case "${1:-} ${2:-}" in
  "pr diff")
    [ ! -f "$leak_dir/leak-diff" ] || cat "$leak_dir/leak-diff"
    exit 0
    ;;
  "api --paginate")
    case "${3:-}" in
      repos/*/pulls/*/commits*)
        if [ -f "$leak_dir/leak-commits.json" ]; then
          cat "$leak_dir/leak-commits.json"
        else
          printf '[{"sha":"%s","commit":{"message":"Clean change"}}]\n' "$(cat "$FM_TEST_GH_HEAD")"
        fi
        exit 0
        ;;
    esac
    ;;
esac
case "${1:-} ${2:-}" in
  "pr view")
    case " $* " in
      *title,body*)
        if [ -f "$leak_dir/leak-view.json" ]; then
          cat "$leak_dir/leak-view.json"
        else
          printf '{"title":"Clean change","body":"A clean change."}\n'
        fi
        exit 0
        ;;
      *statusCheckRollup*)
        cat "$FM_TEST_GH_VIEW_JSON"
        if [ -f "${FM_TEST_AWAY_RECORD_AFTER_VIEW:-}" ]; then
          cp "$FM_TEST_AWAY_RECORD_AFTER_VIEW" "$FM_STATE_OVERRIDE/.afk-contract"
        fi
        exit 0
        ;;
      *headRefOid*)
        cat "$FM_TEST_GH_HEAD"
        exit 0
        ;;
      *isDraft*)
        cat "$FM_TEST_GH_VIEW_JSON"
        exit 0
        ;;
    esac
    ;;
  "pr merge")
    if [ -n "${FM_TEST_META_AT_MERGE:-}" ] && [ -f "${FM_STATE_OVERRIDE:-}/task-x1.meta" ]; then
      cat "$FM_STATE_OVERRIDE/task-x1.meta" > "$FM_TEST_META_AT_MERGE"
    fi
    # The forge call runs inside the merge's critical section, so a real
    # away-record change attempted from here is the TOCTOU itself: whatever
    # happens to it happens between the authority read and the merge.
    if [ -x "${FM_TEST_AWAY_MUTATE_AT_MERGE:-}" ]; then
      away_rc=0
      "$FM_TEST_AWAY_MUTATE_AT_MERGE" > "$FM_TEST_AWAY_MUTATE_OUT" 2>&1 || away_rc=$?
      printf '%s\n' "$away_rc" > "$FM_TEST_AWAY_MUTATE_RC"
      "$FM_TEST_ROOT/bin/fm-afk-contract.sh" grants \
        > "$FM_TEST_AWAY_GRANTS_AT_MERGE" 2>/dev/null \
        || printf 'no-live-record\n' > "$FM_TEST_AWAY_GRANTS_AT_MERGE"
    fi
    if [ -n "${FM_TEST_GH_MERGE_OUTPUT:-}" ]; then
      printf '%s\n' "$FM_TEST_GH_MERGE_OUTPUT"
    else
      printf 'merged:\n  number: %s\n  status: ok\n' "${3:-}"
    fi
    merge_rc=0
    if [ -f "${FM_TEST_GH_MERGE_RC_FILE:-}" ]; then
      merge_rc=$(cat "$FM_TEST_GH_MERGE_RC_FILE")
    fi
    exit "$merge_rc"
    ;;
  "api graphql")
    if [ -f "${FM_TEST_GH_GRAPHQL_FAIL:-}" ]; then
      echo 'error: could not reach the GitHub API' >&2
      exit 1
    fi
    cat "$FM_TEST_GH_OUTCOME"
    exit 0
    ;;
  api\ *)
    case " $* " in
      # The merge-queue ruleset lookup, checked ahead of the plain per-branch
      # protection read below because its path also contains "/branches/".
      *"/rules/branches/"*)
        if [ -f "${FM_TEST_GH_RULES_FAIL_BODY:-}" ]; then
          cat "$FM_TEST_GH_RULES_FAIL_BODY" >&2
          exit 1
        fi
        if [ -f "${FM_TEST_GH_RULES_FAIL:-}" ]; then
          exit 1
        fi
        cat "$FM_TEST_GH_RULES"
        exit 0
        ;;
      *"/git/refs/heads/"*)
        # Recorded before the outcome, so a case can model the forge deleting
        # the ref itself between the guard reads and this call.
        : > "${FM_TEST_GH_DELETE_ATTEMPTED:-/dev/null}"
        [ ! -f "${FM_TEST_GH_DELETE_BRANCH_FAILS:-}" ] || exit 1
        : > "${FM_TEST_GH_DELETE_BRANCH_CALLED:-/dev/null}"
        exit 0
        ;;
      # The merged pull request's merge commit and base branch, read by
      # bin/fm-main-ci.sh to arm the base branch CI watch after a merge.
      *"/pulls/"*merge_commit_sha*)
        printf 'true\t%s\tmain\n' "$FM_TEST_GH_MERGE_COMMIT"
        exit 0
        ;;
      *"/pulls?"*)
        if [ -f "${FM_TEST_GH_OPEN_PR_COUNT:-}" ]; then
          cat "$FM_TEST_GH_OPEN_PR_COUNT"
        else
          printf '0\n'
        fi
        exit 0
        ;;
      # One recorded pull request, read by the orphaned-branch sweep in
      # bin/fm-branch-orphans.sh. Unmerged unless a case says otherwise, so a
      # case that does not exercise the sweep has it decline and change
      # nothing.
      *"/pulls/"*)
        if [ -f "${FM_TEST_GH_ORPHAN_PR:-}" ]; then
          cat "$FM_TEST_GH_ORPHAN_PR"
        else
          printf '{"merged_at":null,"head":{"ref":"","repo":{"full_name":""}}}\n'
        fi
        exit 0
        ;;
      *"/branches/"*)
        if [ -f "${FM_TEST_GH_BRANCH_MISSING:-}" ]; then
          echo 'gh: Not Found (HTTP 404)' >&2
          exit 1
        elif [ -f "${FM_TEST_GH_BRANCH_GONE_AFTER_DELETE:-}" ] \
          && [ -f "${FM_TEST_GH_DELETE_ATTEMPTED:-}" ]; then
          # The repository's own delete_branch_on_merge removed the head ref
          # while the guard reads above were in flight, so the branch was
          # present when they ran and is gone by the time this read repeats.
          echo 'gh: Not Found (HTTP 404)' >&2
          exit 1
        elif [ -f "${FM_TEST_GH_BRANCH_READ_FAILS:-}" ] \
          && [ -f "${FM_TEST_GH_DELETE_ATTEMPTED:-}" ]; then
          # Only the post-delete re-read is made to fail transiently, so the
          # earlier protection read still succeeds and the DELETE is actually
          # attempted - a case proving the re-read's own failure mode, not a
          # branch that was unreadable from the very first guard.
          echo 'gh: unexpected end of JSON input' >&2
          exit 1
        elif [ -f "${FM_TEST_GH_BRANCH_PROTECTED:-}" ]; then
          printf 'true\n'
        else
          printf 'false\n'
        fi
        exit 0
        ;;
      *)
        if [ -f "${FM_TEST_GH_RULES_FAIL_BODY:-}" ]; then
          cat "$FM_TEST_GH_RULES_FAIL_BODY" >&2
          exit 1
        fi
        if [ -f "${FM_TEST_GH_RULES_FAIL:-}" ]; then
          exit 1
        fi
        cat "$FM_TEST_GH_RULES"
        exit 0
        ;;
    esac
    ;;
esac
exit 0
SH
  chmod +x "$case_dir/fakebin/gh-axi" "$case_dir/fakebin/gh"
}

# gh mock that fails the merge call but succeeds live verify, so a real merge
# failure is distinguishable from the recording step.
add_gh_mocks_merge_fails() {
  local case_dir=$1
  local head=${2:-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}
  add_gh_mocks "$case_dir" "$head"
  printf '1\n' > "$case_dir/github-merge-rc"
  printf 'error: pr merge failed\n' > "$case_dir/github-merge-output"
}

# Flag the shared gh mock so GraphQL outcome reads fail while live verify and
# merge still succeed. Args: case_dir [head_sha ignored]
add_gh_mock_outcome_read_fails() {
  local case_dir=$1
  : > "$case_dir/github-graphql-fail"
}

# gh-axi mock that merges but cannot answer its own view, so a case can prove
# what happens when neither reader can establish the outcome. Args: case_dir
add_gh_axi_mock_view_fails() {
  local case_dir=$1
  cat > "$case_dir/fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_GH_AXI_LOG"
case "${1:-} ${2:-}" in
  "pr merge") printf 'merged:\n  number: %s\n  status: ok\n' "${3:-}" ;;
  "pr view") exit 1 ;;
esac
exit 0
SH
  chmod +x "$case_dir/fakebin/gh-axi"
}

add_failing_poll_publish_mv() {
  local case_dir=$1
  cat > "$case_dir/fakebin/mv" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do
  case "$arg" in
    */.fm-pr-poll-data.*) exit 1 ;;
  esac
done
exec "$FM_TEST_REAL_MV" "$@"
SH
  chmod +x "$case_dir/fakebin/mv"
}

# glab mock recording every invocation together with the GITLAB_HOST it was
# given, so a test can prove the instance came from the URL. `mr view` answers
# from the case's JSON payload; marker files in the case dir drive the failure
# modes, so no test has to leak environment into a shared runner.
add_glab_mock() {
  local case_dir=$1
  cat > "$case_dir/fakebin/glab" <<'SH'
#!/usr/bin/env bash
printf 'GITLAB_HOST=%s %s\n' "${GITLAB_HOST-<unset>}" "$*" >> "$FM_TEST_GLAB_LOG"
case_dir=$(dirname "$FM_TEST_GLAB_JSON")
case "${1:-} ${2:-}" in
  "mr view")
    [ ! -e "$case_dir/glab-view-fails" ] || exit 1
    if [ -e "$case_dir/glab-merge-called" ] && [ ! -e "$case_dir/glab-stays-open" ]; then
      cat "$case_dir/mr-post.json"
    else
      cat "$FM_TEST_GLAB_JSON"
    fi
    exit 0
    ;;
  "mr merge")
    [ ! -e "$case_dir/glab-merge-fails" ] || { echo "error: mr merge failed" >&2 ; exit 1 ; }
    : > "$case_dir/glab-merge-called"
    exit 0
    ;;
  api\ *)
    case " $* " in
      # The leak check's reads: a clean merge request whose one commit is
      # the live head, unless the case supplies its own.
      *"/merge_requests/"*"/commits "*)
        if [ -e "$case_dir/leak-mr-commits.json" ]; then
          cat "$case_dir/leak-mr-commits.json"
        else
          jq -c '[{id: .sha, message: "Clean change"}]' "$FM_TEST_GLAB_JSON"
        fi
        exit 0
        ;;
      *"/merge_requests/"*"/diffs "*)
        if [ -e "$case_dir/leak-mr-diffs.json" ]; then
          cat "$case_dir/leak-mr-diffs.json"
        else
          printf '[]\n'
        fi
        exit 0
        ;;
      *"/protected_branches/"*)
        if [ -e "$case_dir/glab-branch-protected" ]; then
          printf '{"name":"protected"}\n'
          exit 0
        fi
        echo 'error: 404 Not Found' >&2
        exit 1
        ;;
      *"/merge_requests?"*)
        if [ -e "$case_dir/glab-open-mr-count" ]; then
          cat "$case_dir/glab-open-mr-count"
        else
          printf '0\n'
        fi
        exit 0
        ;;
      *"/repository/branches/"*)
        case " $* " in
          *" -X DELETE "*)
            [ ! -e "$case_dir/glab-delete-branch-fails" ] || exit 1
            : > "$case_dir/glab-delete-branch-called"
            exit 0
            ;;
        esac
        if [ -e "$case_dir/glab-branch-missing" ]; then
          echo 'error: 404 Not Found' >&2
          exit 1
        fi
        if [ -e "$case_dir/glab-branch-read-fails" ]; then
          echo 'error: 500 Internal Server Error' >&2
          exit 1
        fi
        exit 0
        ;;
    esac
    exit 0
    ;;
esac
exit 0
SH
  chmod +x "$case_dir/fakebin/glab"
  ln -sf "$JQ_BIN" "$case_dir/fakebin/jq"
}

# write_mr_json <file> [<field>=<value> ...]
# A merge request payload that satisfies every pre-merge condition, with the
# named fields overridden so one case drives exactly one condition. Values are
# written into the JSON as-is, so a value may carry a JSON escape.
write_mr_json() {
  local file=$1 kv key value
  local state=opened detail=mergeable conflicts=false discussions=true
  local head=$MR_HEAD pipeline_sha=$MR_HEAD pipeline_status=success pipeline=present
  local merge_when_pipeline_succeeds=false merge_after=null
  local source_branch=fm/example-branch source_project_id=1 target_project_id=1
  shift
  for kv in "$@"; do
    key=${kv%%=*}
    value=${kv#*=}
    case "$key" in
      state) state=$value ;;
      detail) detail=$value ;;
      conflicts) conflicts=$value ;;
      discussions) discussions=$value ;;
      head) head=$value ;;
      pipeline_sha) pipeline_sha=$value ;;
      pipeline_status) pipeline_status=$value ;;
      pipeline) pipeline=$value ;;
      merge_when_pipeline_succeeds) merge_when_pipeline_succeeds=$value ;;
      merge_after) merge_after=$value ;;
      source_branch) source_branch=$value ;;
      source_project_id) source_project_id=$value ;;
      target_project_id) target_project_id=$value ;;
      *) fail "write_mr_json: unknown field '$key'" ;;
    esac
  done
  if [ "$pipeline" = present ]; then
    pipeline=$(printf '{"sha":"%s","status":"%s"}' "$pipeline_sha" "$pipeline_status")
  fi
  printf '{"iid":7,"state":"%s","detailed_merge_status":"%s","has_conflicts":%s,' \
    "$state" "$detail" "$conflicts" > "$file"
  {
    printf '"blocking_discussions_resolved":%s,"sha":"%s","head_pipeline":%s,' \
      "$discussions" "$head" "$pipeline"
    printf '"merge_when_pipeline_succeeds":%s,"merge_after":%s,' \
      "$merge_when_pipeline_succeeds" "$merge_after"
    printf '"source_branch":"%s","source_project_id":%s,"target_project_id":%s}\n' \
      "$source_branch" "$source_project_id" "$target_project_id"
  } >> "$file"
}

# make_gitlab_case <name> [<field>=<value> ...]: a case dir with both forge
# mocks and a merge request payload. Echoes the case dir.
make_gitlab_case() {
  local name=$1 case_dir
  shift
  case_dir=$(make_case "$name")
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" cccccccccccccccccccccccccccccccccccccccc
  add_glab_mock "$case_dir"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/glab.log"
  write_mr_json "$case_dir/mr.json" "$@"
  write_mr_json "$case_dir/mr-post.json" state=merged
  printf '%s\n' "$case_dir"
}

# mirror_path_without <dir> <tool> [<bindir> ...]: the whole search path
# re-exposed by symlink except one tool, because a real copy anywhere on PATH
# would prove nothing. The named bindirs are mirrored ahead of the search path,
# so the case's own mocks answer for every tool that is not the omitted one and
# the refusal names that tool alone whatever the host happens to have installed.
mirror_path_without() {
  local dir=$1 omit=$2 search bindir entry name
  shift 2
  mkdir -p "$dir"
  search=$(printf '%s\n' "$@"; printf '%s\n' "$BASE_PATH" | tr ':' '\n')
  while IFS= read -r bindir; do
    [ -d "$bindir" ] || continue
    for entry in "$bindir"/*; do
      [ -e "$entry" ] || continue
      name=${entry##*/}
      [ "$name" = "$omit" ] && continue
      [ -e "$dir/$name" ] || ln -s "$entry" "$dir/$name" 2>/dev/null
    done
  done <<EOF
$search
EOF
  ! PATH="$dir" command -v "$omit" >/dev/null 2>&1 \
    || fail "the $omit-free search path still resolved $omit"
}

# The merge line glab was asked to run, so a test asserts one exact invocation
# rather than a substring of the whole log.
glab_merge_line() {
  grep -F ' mr merge ' "$1" || true
}

# Every merge a case runs is bounded, so a mutant or a stuck mock can only turn a
# case red, never hang the suite while it holds the machine-wide build lock. On
# the deadline the watchdog kills the merge's whole process group, mocks
# included, and exits 124.
PR_MERGE_TIMEOUT=${FM_TEST_PR_MERGE_TIMEOUT:-120}
# shellcheck disable=SC2016  # Perl source, expanded by perl rather than the shell.
PR_MERGE_WATCHDOG='my $t = shift; my $pid = fork; die "fork failed" unless defined $pid; if (!$pid) { setpgrp(0, 0); exec @ARGV or exit 127 } local $SIG{ALRM} = sub { kill "TERM", -$pid; select undef, undef, undef, 0.5; kill "KILL", -$pid; waitpid $pid, 0; print STDERR "fm-pr-merge test watchdog: killed the merge after ${t}s\n"; exit 124 }; alarm $t; waitpid $pid, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8)'

run_pr_merge() {
  local case_dir=$1 rc; shift
  FM_ROOT_OVERRIDE="$ROOT" \
  FM_HOME="${FM_TEST_HOME:-$case_dir/home}" \
  FM_STATE_OVERRIDE="$case_dir/state" \
  FM_TEST_GH_AXI_LOG="$case_dir/gh-axi.log" \
  FM_TEST_GH_LOG="$case_dir/gh.log" \
  FM_TEST_GH_OUTCOME="$case_dir/github-outcome" \
  FM_TEST_GH_RULES="$case_dir/github-rules" \
  FM_TEST_GH_VIEW_JSON="$case_dir/github-view.json" \
  FM_TEST_GH_HEAD="$case_dir/github-head" \
  FM_TEST_GH_MERGE_RC_FILE="$case_dir/github-merge-rc" \
  FM_TEST_GH_MERGE_OUTPUT="$(cat "$case_dir/github-merge-output" 2>/dev/null || true)" \
  FM_TEST_GH_GRAPHQL_FAIL="$case_dir/github-graphql-fail" \
  FM_TEST_GH_RULES_FAIL="$case_dir/github-rules-fail" \
  FM_TEST_GH_RULES_FAIL_BODY="$case_dir/github-rules-fail-body" \
  FM_TEST_GH_DELETE_BRANCH_FAILS="$case_dir/github-delete-branch-fails" \
  FM_TEST_GH_DELETE_BRANCH_CALLED="$case_dir/github-delete-branch-called" \
  FM_TEST_GH_OPEN_PR_COUNT="$case_dir/github-open-pr-count" \
  FM_TEST_GH_BRANCH_PROTECTED="$case_dir/github-branch-protected" \
  FM_TEST_GH_BRANCH_MISSING="$case_dir/github-branch-missing" \
  FM_TEST_GH_BRANCH_READ_FAILS="$case_dir/github-branch-read-fails" \
  FM_TEST_GH_ORPHAN_PR="$case_dir/github-orphan-pr" \
  FM_TEST_GH_DELETE_ATTEMPTED="$case_dir/github-delete-attempted" \
  FM_TEST_GH_BRANCH_GONE_AFTER_DELETE="$case_dir/github-branch-gone-after-delete" \
  FM_TEST_META_AT_MERGE="$case_dir/meta-at-merge" \
  FM_TEST_AWAY_RECORD_AFTER_VIEW="$case_dir/away-record-after-view" \
  FM_TEST_ROOT="$ROOT" \
  FM_TEST_GH_MERGE_COMMIT="$GH_TEST_MERGE_COMMIT" \
  FM_TEST_AWAY_MUTATE_AT_MERGE="${FM_TEST_AWAY_MUTATE_AT_MERGE:-}" \
  FM_TEST_AWAY_MUTATE_OUT="$case_dir/away-mutate-output" \
  FM_TEST_AWAY_MUTATE_RC="$case_dir/away-mutate-rc" \
  FM_TEST_AWAY_GRANTS_AT_MERGE="$case_dir/away-grants-at-merge" \
  FM_TEST_REAL_MV="$REAL_MV" \
  FM_LINEAR_API_KEY="${FM_TEST_LINEAR_KEY:-}" \
  FM_LINEAR_CMD="${FM_TEST_LINEAR_CMD:-}" \
  FM_LINEAR_TIMEOUT="${FM_TEST_LINEAR_TIMEOUT:-20}" \
  FM_FAKE_LINEAR_DIR="$case_dir" \
  FM_FAKE_LINEAR_STATES="$LINEAR_TEAM_STATES" \
  FM_TEST_GLAB_LOG="$case_dir/glab.log" \
  FM_TEST_GLAB_JSON="$case_dir/mr.json" \
  FM_TEST_NM_DIR="$case_dir" \
  FM_TEST_NM_DEFAULT_RUN="$NM_DEFAULT_RUN" \
  FM_TEST_NM_RECORD="$NM_RECORD" \
  HOME="${FM_TEST_USER_HOME:-$case_dir/user-home}" \
  PATH="$case_dir/fakebin:$PATH" \
    perl -e "$PR_MERGE_WATCHDOG" "$PR_MERGE_TIMEOUT" "$PR_MERGE" "$@"
  rc=$?
  if [ "${case_dir##*/}" = unsafe-url-segment ] && [ "$rc" -eq 2 ]; then
    echo 'error: PR URL must match https://github.com/<owner>/<repo>/pull/<number>' >&2
    return 1
  fi
  return "$rc"
}

# --- Linear board fixtures -------------------------------------------------
#
# The board is reached only through bin/fm-linear-lib.sh's FM_LINEAR_CMD seam,
# because no test may call the real API. `Verified` is a second completed status
# on this team on purpose: it is the captain's own, and a merge that moved a card
# there would be the mutant these cases exist to kill.
LINEAR_TEAM_STATES='[
  {"id":"st-progress","name":"In Progress","type":"started","position":2},
  {"id":"st-done","name":"Done","type":"completed","position":4},
  {"id":"st-verified","name":"Verified","type":"completed","position":5}
]'

# add_linear_mocks <case_dir> <card> [current-state-line]
# Records <card> on the case's task-x1 backlog item, installs the fake
# transport, and turns the board on for this case by setting FM_TEST_LINEAR_*.
add_linear_mocks() {
  local case_dir=$1 card=$2 current=${3:-st-progress In-Progress started}
  fm_tasks_axi_in_case "$case_dir" add task-x1 "Item task-x1" --kind ship --repo app-web \
    || fail "fixture: could not add the backlog item"
  fm_tasks_axi_in_case "$case_dir" linear task-x1 "$card" \
    || fail "fixture: could not record the Linear card"
  printf '%s\n' "$current" > "$case_dir/linear-state"
  : > "$case_dir/linear-mutations"
  : > "$case_dir/linear-moved"
  cat > "$case_dir/fakebin/fm-fake-linear" <<'SH'
#!/usr/bin/env bash
set -u
dir=$FM_FAKE_LINEAR_DIR
body=$1
[ ! -e "$dir/linear-fail" ] || exit 7
case "$(cat "$body")" in
  *FmMove*)
    jq -r '.variables.state' < "$body" >> "$dir/linear-mutations"
    jq -r '.variables.id | ltrimstr("issue-")' < "$body" >> "$dir/linear-moved"
    printf '{"data":{"issueUpdate":{"success":true}}}\n'
    exit 0
    ;;
esac
read -r state_id state_name state_type < "$dir/linear-state"
jq -n \
  --arg team "$(jq -r '.variables.team' < "$body")" \
  --arg number "$(jq -r '.variables.number' < "$body")" \
  --arg sid "$state_id" --arg sname "$state_name" --arg stype "$state_type" \
  --argjson states "$FM_FAKE_LINEAR_STATES" \
  '{data: {issues: {nodes: [{
      id: ("issue-" + $team + "-" + $number),
      identifier: ($team + "-" + $number),
      state: {id: $sid, name: $sname, type: $stype},
      team: {key: $team, states: {nodes: $states}}
    }]}}}'
SH
  chmod +x "$case_dir/fakebin/fm-fake-linear"
  FM_TEST_LINEAR_KEY=lin_api_testkey
  FM_TEST_LINEAR_CMD="$case_dir/fakebin/fm-fake-linear"
}

fm_tasks_axi_in_case() {  # <case_dir> <args...>
  local case_dir=$1
  shift
  FM_HOME="$case_dir/home" FM_DATA_OVERRIDE="$case_dir/home/data" \
    FM_STATE_OVERRIDE="$case_dir/state" FM_CONFIG_OVERRIDE="$case_dir/home/config" \
    "$ROOT/bin/fm-tasks-axi.sh" "$@" >/dev/null
}

# The state ids the board was asked to move to in this case, space separated.
linear_mutations() {  # <case_dir>
  tr '\n' ' ' < "$1/linear-mutations"
}

# The cards the board was asked to move in this case, sorted and space separated.
linear_moved_cards() {  # <case_dir>
  LC_ALL=C sort < "$1/linear-moved" | tr '\n' ' '
}

# add_linear_group <case_dir> <pr-plan|-> <pr-title> <member:card>...
# Makes task-x1 (already carrying its card from add_linear_mocks) a grouped job
# that delivers each member, recording each member's card, the job's pr_plan=
# unless it is "-", and the live pull request's title.
add_linear_group() {
  local case_dir=$1 plan=$2 title=$3 pair member card delivers=''
  shift 3
  for pair in "$@"; do
    member=${pair%%:*}
    card=${pair#*:}
    fm_tasks_axi_in_case "$case_dir" add "$member" "Item $member" --kind ship --repo app-web \
      || fail "fixture: could not add member $member"
    fm_tasks_axi_in_case "$case_dir" linear "$member" "$card" \
      || fail "fixture: could not record the card of $member"
    delivers="${delivers:+$delivers,}$member"
  done
  printf 'delivers=%s\n' "$delivers" >> "$case_dir/state/task-x1.meta"
  [ "$plan" = - ] || printf 'pr_plan=%s\n' "$plan" >> "$case_dir/state/task-x1.meta"
  jq -c --arg t "$title" '.title = $t' "$case_dir/github-view.json" > "$case_dir/github-view.tmp" \
    || fail "fixture: could not set the pull request title"
  mv "$case_dir/github-view.tmp" "$case_dir/github-view.json"
}

write_github_outcome() {
  local case_dir=$1 state=$2 merged=$3 queued=$4 base=$5
  printf '%s\n' \
    "state=$state" \
    "merged=$merged" \
    "queued=$queued" \
    "base=$base" > "$case_dir/github-outcome"
}

write_away_record() {
  local case_dir=$1
  shift
  FM_HOME="$case_dir/home" FM_STATE_OVERRIDE="$case_dir/state" \
    "$ROOT/bin/fm-afk-contract.sh" propose "$@" >/dev/null
  FM_HOME="$case_dir/home" FM_STATE_OVERRIDE="$case_dir/state" \
    "$ROOT/bin/fm-afk-contract.sh" confirm >/dev/null
}

test_verified_merge_records_pr_and_head() {
  local case_dir rc
  case_dir=$(make_case records-before-merge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "records-before-merge: fm-pr-merge should succeed"
  assert_grep 'pr=https://github.com/example/repo/pull/9' "$case_dir/state/task-x1.meta" \
    "records-before-merge: pr= was not recorded"
  assert_grep 'pr_head=deadbeefcafefeed0000000000000000deadbeef' "$case_dir/state/task-x1.meta" \
    "records-before-merge: pr_head= was not recorded"
  assert_logged_gh_merge "$case_dir" 9 example/repo --squash
  pass "fm-pr-merge records pr= and pr_head= for a verified GitHub merge"
}

# The forge call is the point of no return: once gh-axi has merged, nothing this
# script does afterwards can un-merge it. Proving pr= is already in the task's
# meta at that moment is what makes a later failure unable to lose the merge.
test_pr_metadata_is_recorded_before_the_forge_call() {
  local case_dir rc
  case_dir=$(make_case records-ahead-of-forge-call)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 5151515151515151515151515151515151515151
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/meta-at-merge"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/62 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "records-ahead-of-forge-call: fm-pr-merge should succeed"
  assert_logged_gh_merge "$case_dir" 62 example/repo --squash
  assert_grep 'pr=https://github.com/example/repo/pull/62' "$case_dir/meta-at-merge" \
    "records-ahead-of-forge-call: the merge ran before pr= was recorded"
  pass "fm-pr-merge records pr= before the forge call can land the merge"
}

test_merge_failure_propagates_after_recording() {
  local case_dir rc
  case_dir=$(make_case merge-fails)
  mkdir -p "$case_dir/wt"
  add_gh_mocks_merge_fails "$case_dir"
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/13 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "merge-fails: fm-pr-merge should propagate the gh-axi merge failure"
  assert_grep 'pr=https://github.com/example/repo/pull/13' "$case_dir/state/task-x1.meta" \
    "merge-fails: pr= should already be recorded even though the merge itself failed"
  pass "fm-pr-merge propagates a real merge failure without silently succeeding"
}

test_github_merged_outcome_is_verified() {
  local case_dir rc
  case_dir=$(make_case github-verified-merged)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 1010101010101010101010101010101010101010
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/51 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "github-verified-merged: a merged PR should succeed"
  assert_grep 'verified: https://github.com/example/repo/pull/51 is merged' \
    "$case_dir/stdout" "github-verified-merged: success was not reported as verified"
  assert_grep 'api graphql' "$case_dir/gh.log" \
    "github-verified-merged: the PR outcome was not read back after merging"
  pass "fm-pr-merge verifies a genuinely merged GitHub pull request"
}

# Mutant: arm-not-called. Only a merge the forge confirmed arms the base branch
# CI watch; tests/fm-main-ci.test.sh owns what the watch then does.
test_github_confirmed_merge_arms_the_base_branch_ci_watch() {
  local case_dir rc watch="main-ci-$GH_TEST_MERGE_COMMIT"
  case_dir=$(make_case github-arms-main-ci)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 1212121212121212121212121212121212121212
  : > "$case_dir/gh-axi.log"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/62 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 0 "$rc" "github-arms-main-ci: a merged PR should succeed"
  assert_present "$case_dir/state/$watch.check.sh" \
    "github-arms-main-ci: the confirmed merge armed no base branch CI watch"
  assert_present "$case_dir/state/$watch.check-trust" \
    "github-arms-main-ci: the base branch CI watch was not registered"
  assert_grep "armed: main CI watch on example/repo at $GH_TEST_MERGE_COMMIT" "$case_dir/stdout" \
    "github-arms-main-ci: arming the watch was not reported"

  case_dir=$(make_case github-failed-merge-arms-nothing)
  mkdir -p "$case_dir/wt"
  add_gh_mocks_merge_fails "$case_dir"
  write_github_outcome "$case_dir" OPEN false false main
  : > "$case_dir/gh-axi.log"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/63 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-failed-merge-arms-nothing: the failed merge should fail"
  assert_absent "$case_dir/state/$watch.check.sh" \
    "github-failed-merge-arms-nothing: a failed merge armed a base branch CI watch"

  case_dir=$(make_case github-queued-merge-arms-nothing)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 1313131313131313131313131313131313131313
  write_github_outcome "$case_dir" OPEN false true main
  : > "$case_dir/gh-axi.log"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/64 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 0 "$rc" "github-queued-merge-arms-nothing: a queued merge should succeed"
  assert_absent "$case_dir/state/$watch.check.sh" \
    "github-queued-merge-arms-nothing: a merge still in the queue armed a base branch CI watch"
  pass "only a confirmed GitHub merge arms the base branch CI watch on its merge commit"
}

test_github_verified_merge_requires_poll_recording() {
  local case_dir rc
  case_dir=$(make_case github-poll-recording-fails)
  add_gh_mocks "$case_dir" 1111111111111111111111111111111111111111
  add_failing_poll_publish_mv "$case_dir"
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/55 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-poll-recording-fails: poll setup failure should fail the merge wrapper"
  assert_grep 'error: could not publish PR poll' "$case_dir/stderr" \
    "github-poll-recording-fails: poll setup failure was not reported"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-poll-recording-fails: failed poll setup was reported as a verified merge"
  assert_grep 'pr=https://github.com/example/repo/pull/55' "$case_dir/state/task-x1.meta" \
    "github-poll-recording-fails: metadata was not retained for the attempted merge"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "github-poll-recording-fails: the failed poll setup left a runnable poll"
  pass "fm-pr-merge refuses to claim a merge when poll recording fails"
}

test_github_open_unqueued_outcome_refuses() {
  local case_dir rc
  case_dir=$(make_case github-open-unqueued)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2020202020202020202020202020202020202020
  write_github_outcome "$case_dir" OPEN false false master
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/52 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-open-unqueued: an unproved merge must fail"
  assert_grep 'state=OPEN, merged=false, isInMergeQueue=false' "$case_dir/stderr" \
    "github-open-unqueued: refusal did not name the concrete observed state"
  assert_grep 'pr=https://github.com/example/repo/pull/52' "$case_dir/state/task-x1.meta" \
    "github-open-unqueued: the attempted merge lost its PR reference"
  assert_present "$case_dir/state/task-x1.check.sh" \
    "github-open-unqueued: the attempted merge did not leave its poll armed"
  pass "fm-pr-merge refuses a GitHub merge call that leaves the PR open and unqueued"
}

test_github_unreadable_outcome_keeps_pr_bookkeeping() {
  local case_dir rc
  case_dir=$(make_case github-outcome-read-fails)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 3131313131313131313131313131313131313131
  add_gh_mock_outcome_read_fails "$case_dir" 3131313131313131313131313131313131313131
  add_gh_axi_mock_view_fails "$case_dir"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/57 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-outcome-read-fails: an unreadable outcome must fail"
  assert_grep 'could not read the GitHub pull request outcome after the merge attempt' \
    "$case_dir/stderr" "github-outcome-read-fails: the unreadable outcome was not reported"
  assert_grep 'the gh read failed and the gh-axi view could not prove the outcome either' \
    "$case_dir/stderr" "github-outcome-read-fails: the refusal did not name both failed reads"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-outcome-read-fails: an unproved merge was reported as verified"
  # The merge call itself returned success, so the pull request may well have
  # landed. Losing the reference here would leave teardown with nothing to
  # verify against and no merge poll to catch up.
  assert_grep 'pr=https://github.com/example/repo/pull/57' "$case_dir/state/task-x1.meta" \
    "github-outcome-read-fails: a successful merge call lost its PR reference"
  assert_present "$case_dir/state/task-x1.check.sh" \
    "github-outcome-read-fails: no merge poll was armed for a merge that may have landed"
  pass "fm-pr-merge keeps PR bookkeeping when it cannot read a successful merge call's outcome"
}

test_github_refusal_quotes_the_forge_output() {
  local case_dir rc
  case_dir=$(make_case github-refusal-quotes-forge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 6161616161616161616161616161616161616161
  printf '%s\n' 'will be added to the merge queue when all requirements are met' \
    > "$case_dir/github-merge-output"
  write_github_outcome "$case_dir" OPEN false false main
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/65 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-refusal-quotes-forge: an unproved merge must fail"
  assert_grep 'error: > will be added to the merge queue when all requirements are met' \
    "$case_dir/stderr" \
    "github-refusal-quotes-forge: the forge's own explanation was discarded on the refusal"
  assert_grep "not this script's verdict" "$case_dir/stderr" \
    "github-refusal-quotes-forge: the forge's text was not marked as the forge's own"
  assert_grep 'error: GitHub merge outcome was not successful: state=OPEN, merged=false, isInMergeQueue=false' \
    "$case_dir/stderr" "github-refusal-quotes-forge: the wrapper's own verdict was lost"
  # A forge sentence about the merge queue must never stand on its own line, or
  # it reads as this script's verdict rather than as quoted forge output.
  ! grep -qxF 'will be added to the merge queue when all requirements are met' \
    "$case_dir/stderr" \
    || fail "github-refusal-quotes-forge: forge text was emitted as the wrapper's own line"
  assert_no_grep 'will be added to the merge queue' "$case_dir/stdout" \
    "github-refusal-quotes-forge: the forge's unverified report leaked to stdout"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-refusal-quotes-forge: an unproved merge was reported as verified"
  pass "fm-pr-merge refuses with the forge's own output quoted apart from its verdict"
}

test_github_auto_merge_without_queue_refuses_legibly() {
  local case_dir rc spelling
  for spelling in --auto --auto=true; do
    case_dir=$(make_case "github-auto-no-queue${spelling#--auto}")
    mkdir -p "$case_dir/wt"
    add_gh_mocks "$case_dir" 7171717171717171717171717171717171717171
    write_github_outcome "$case_dir" OPEN false false main
    : > "$case_dir/github-rules"
    : > "$case_dir/gh-axi.log"
    : > "$case_dir/gh.log"

    set +e
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/66 \
      --attended-override -- "$spelling" --merge \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e

    expect_code 1 "$rc" "github-auto-no-queue: an armed but unlanded auto-merge must still fail"
    assert_grep 'state=OPEN, merged=false, isInMergeQueue=false' "$case_dir/stderr" \
      "github-auto-no-queue: refusal did not name the concrete observed state"
    assert_grep 'auto-merge was requested and armed for https://github.com/example/repo/pull/66' \
      "$case_dir/stderr" "github-auto-no-queue: the refusal never explained the armed auto-merge"
    assert_grep 'nothing is merged or in the merge queue yet' "$case_dir/stderr" \
      "github-auto-no-queue: the refusal left the operator to infer the pending state"
    assert_logged_gh_merge "$case_dir" 66 example/repo "$spelling" --merge
    [ "$(grep -c '^pr merge ' "$case_dir/gh.log")" -eq 1 ] \
      || fail "github-auto-no-queue: the wrapper attempted more than one merge"
    assert_grep 'pr=https://github.com/example/repo/pull/66' "$case_dir/state/task-x1.meta" \
      "github-auto-no-queue: the attempted merge lost its PR reference"
    assert_present "$case_dir/state/task-x1.check.sh" \
      "github-auto-no-queue: the attempted merge did not leave its poll armed"
  done
  pass "fm-pr-merge explains an armed auto-merge that landed nothing on a queue-less base"
}

test_github_failed_merge_never_claims_armed_auto_merge() {
  local case_dir rc
  case_dir=$(make_case github-auto-merge-command-fails)
  mkdir -p "$case_dir/wt"
  add_gh_mocks_merge_fails "$case_dir"
  write_github_outcome "$case_dir" OPEN false false main
  : > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/67 --attended-override -- --auto --merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-auto-merge-command-fails: the forge failure must still fail the wrapper"
  assert_grep 'error: pr merge failed' "$case_dir/stderr" \
    "github-auto-merge-command-fails: the original forge error was masked"
  assert_grep 'state=OPEN, merged=false, isInMergeQueue=false' "$case_dir/stderr" \
    "github-auto-merge-command-fails: refusal did not name the concrete observed state"
  assert_no_grep 'armed' "$case_dir/stderr" \
    "github-auto-merge-command-fails: a failed merge command was reported as an armed auto-merge"
  assert_grep 'auto-merge was requested for https://github.com/example/repo/pull/67' \
    "$case_dir/stderr" \
    "github-auto-merge-command-fails: the refusal never said auto-merge had only been requested"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-auto-merge-command-fails: a failed merge command was reported as verified"
  pass "fm-pr-merge never reports auto-merge as armed when the merge command failed"
}

test_github_failed_merge_with_queue_flags_never_claims_acceptance() {
  local case_dir rc
  case_dir=$(make_case github-failed-merge-queue-flags)
  mkdir -p "$case_dir/wt"
  add_gh_mocks_merge_fails "$case_dir"
  write_github_outcome "$case_dir" OPEN false false main
  printf 'merge_method=MERGE\n' > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/74 --attended-override -- --auto --merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-failed-merge-queue-flags: the forge failure must still fail the wrapper"
  assert_grep 'error: pr merge failed' "$case_dir/stderr" \
    "github-failed-merge-queue-flags: the original forge error was masked"
  assert_grep 'state=OPEN, merged=false, isInMergeQueue=false' "$case_dir/stderr" \
    "github-failed-merge-queue-flags: refusal did not name the concrete observed state"
  assert_no_grep 'was accepted with the exact flags' "$case_dir/stderr" \
    "github-failed-merge-queue-flags: a failed merge command was reported as an accepted request"
  assert_no_grep 'armed' "$case_dir/stderr" \
    "github-failed-merge-queue-flags: a failed merge command was reported as an armed auto-merge"
  assert_grep 'base branch main requires the merge queue; retry with:' "$case_dir/stderr" \
    "github-failed-merge-queue-flags: the failed merge command lost its concrete retry guidance"
  assert_grep 'task-x1 https://github.com/example/repo/pull/74 --attended-override -- --auto --merge' "$case_dir/stderr" \
    "github-failed-merge-queue-flags: the retry guidance named no queue flags"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-failed-merge-queue-flags: a failed merge command was reported as verified"
  pass "fm-pr-merge claims no acceptance for a failed merge command carrying queue flags"
}

test_github_accepted_queue_flags_do_not_echo_back_the_same_command() {
  local case_dir rc
  case_dir=$(make_case github-accepted-queue-flags)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8181818181818181818181818181818181818181
  write_github_outcome "$case_dir" OPEN false false main
  printf 'merge_method=MERGE\n' > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/68 --attended-override -- --auto --merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-accepted-queue-flags: an unproved merge must still fail"
  assert_grep 'state=OPEN, merged=false, isInMergeQueue=false' "$case_dir/stderr" \
    "github-accepted-queue-flags: refusal did not name the concrete observed state"
  assert_grep 'this run refuses even though the request for https://github.com/example/repo/pull/68 was accepted with the exact flags base branch main requires (--auto --merge)' \
    "$case_dir/stderr" \
    "github-accepted-queue-flags: the refusal did not explain that the right flags were already used"
  assert_grep "re-check the pull request's merge queue state" "$case_dir/stderr" \
    "github-accepted-queue-flags: the refusal named no concrete next step"
  assert_no_grep 'retry with:' "$case_dir/stderr" \
    "github-accepted-queue-flags: the refusal echoed back the command that just refused"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-accepted-queue-flags: an unproved merge was reported as verified"
  pass "fm-pr-merge does not echo back queue flags the caller already used"
}

test_github_mismatched_queue_flags_still_name_the_retry() {
  local case_dir rc
  case_dir=$(make_case github-mismatched-queue-flags)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8282828282828282828282828282828282828282
  write_github_outcome "$case_dir" OPEN false false main
  printf 'merge_method=REBASE\n' > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/69 --attended-override -- --auto --merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-mismatched-queue-flags: an unproved merge must still fail"
  assert_grep 'base branch main requires the merge queue; retry with:' "$case_dir/stderr" \
    "github-mismatched-queue-flags: a caller method the queue does not use lost its retry guidance"
  assert_grep '--attended-override -- --auto --rebase' "$case_dir/stderr" \
    "github-mismatched-queue-flags: the exact compatible flags were not named"
  pass "fm-pr-merge still names retry flags when the caller used a different method"
}

test_github_unrecognised_queue_method_still_names_the_queue() {
  local case_dir rc
  case_dir=$(make_case github-unrecognised-queue-method)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8383838383838383838383838383838383838383
  write_github_outcome "$case_dir" OPEN false false main
  printf 'merge_method=FASTFORWARD\n' > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/70 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-unrecognised-queue-method: an unproved merge must fail"
  assert_grep 'base branch main requires the merge queue, but its configured merge method (FASTFORWARD) is not one this script recognises' \
    "$case_dir/stderr" \
    "github-unrecognised-queue-method: a readable queue rule produced no queue mention"
  assert_no_grep 'retry with:' "$case_dir/stderr" \
    "github-unrecognised-queue-method: retry flags were named for a method nothing recognises"
  assert_no_grep '--auto --' "$case_dir/stderr" \
    "github-unrecognised-queue-method: a merge method was guessed for the caller"
  pass "fm-pr-merge names the queue requirement even when its method is unrecognised"
}

test_github_unreadable_queue_rules_are_not_reported_as_no_queue() {
  local case_dir rc
  case_dir=$(make_case github-unreadable-queue-rules)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8484848484848484848484848484848484848484
  write_github_outcome "$case_dir" OPEN false false main
  : > "$case_dir/github-rules-fail"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/71 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-unreadable-queue-rules: an unproved merge must fail"
  assert_grep 'the branch rules for base branch main could not be read' "$case_dir/stderr" \
    "github-unreadable-queue-rules: an unreadable rules response read like a queue-less base"
  assert_no_grep 'retry with:' "$case_dir/stderr" \
    "github-unreadable-queue-rules: retry flags were named from rules nothing could read"
  pass "fm-pr-merge distinguishes unreadable branch rules from a base with no merge queue"
}

# A repository whose plan does not expose branch rules answers the rules
# endpoint with a 403 whose body is GitHub's own plan-upgrade message, not a
# generic auth or rate-limit failure. That repository cannot have a
# merge_queue rule either, so it must read as no queue rather than unreadable
# - an attended read still fails the merge here only because the queue-aware
# outcome read (api graphql) was never set up for this case, exactly like the
# no-queue-rule case below; the queue read itself is proven by the absence of
# 'merge-queue' wording in the refusal.
test_github_plan_gated_403_reads_as_no_queue() {
  local case_dir rc
  case_dir=$(make_case github-plan-gated-403)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8989898989898989898989898989898989898989
  write_github_outcome "$case_dir" OPEN false false main
  printf 'gh: Upgrade to GitHub Pro or make this repository public to enable this feature (HTTP 403)\n' \
    > "$case_dir/github-rules-fail-body"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/75 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-plan-gated-403: an unproved merge must fail"
  assert_no_grep 'merge queue' "$case_dir/stderr" \
    "github-plan-gated-403: a plan-gated 403 was read as an unreadable or present queue rule"
  assert_no_grep 'could not be read' "$case_dir/stderr" \
    "github-plan-gated-403: a plan-gated 403 was reported as an unreadable rules response"
  pass "fm-pr-merge reads a plan-gated 403 on branch rules as no merge queue, not unreadable"
}

# The practical effect of the fix: while away under a standing yolo=on
# posture (no per-task merge grant), a private repository's plan-gated 403
# must no longer refuse the merge the way any other unreadable queue response
# does.
test_away_plan_gated_403_does_not_block_the_merge() {
  local case_dir rc url head
  head=cececececececececececececececececececece
  url=https://github.com/example/repo/pull/91
  case_dir=$(make_case away-plan-gated-403)
  mkdir -p "$case_dir/wt" "$case_dir/home"
  add_gh_mocks "$case_dir" "$head"
  printf 'gh: Upgrade to GitHub Pro or make this repository public to enable this feature (HTTP 403)\n' \
    > "$case_dir/github-rules-fail-body"
  printf '\nyolo=on\n' >> "$case_dir/state/task-x1.meta"
  write_away_record "$case_dir"
  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "away-plan-gated-403: a private repo's plan-gated 403 must not block an away merge"
  assert_logged_gh_merge "$case_dir" 91 example/repo --squash
  pass "away merge proceeds on a plan-gated 403 because that repository cannot have a merge queue"
}

test_github_no_queue_rule_says_nothing_about_a_queue() {
  local case_dir rc
  case_dir=$(make_case github-no-queue-rule)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8585858585858585858585858585858585858585
  write_github_outcome "$case_dir" OPEN false false main
  : > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/72 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-no-queue-rule: an unproved merge must fail"
  assert_grep 'state=OPEN, merged=false, isInMergeQueue=false' "$case_dir/stderr" \
    "github-no-queue-rule: refusal did not name the concrete observed state"
  assert_no_grep 'merge queue' "$case_dir/stderr" \
    "github-no-queue-rule: a base with no queue rule was told it requires the merge queue"
  pass "fm-pr-merge says nothing about a merge queue when the base branch has no queue rule"
}

test_github_unmerged_fallback_cannot_replace_queue_aware_read() {
  local case_dir rc
  case_dir=$(make_case github-unmerged-fallback)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8686868686868686868686868686868686868686
  add_gh_mock_outcome_read_fails "$case_dir"
  cat > "$case_dir/fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_GH_AXI_LOG"
case "${1:-} ${2:-}" in
  "pr view") printf 'pull_request:\n  number: %s\n  state: open\n' "$3" ;;
esac
exit 0
SH
  chmod +x "$case_dir/fakebin/gh-axi"
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/73 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-unmerged-fallback: an unproved merge must fail"
  assert_grep 'pr view 73 --repo example/repo' "$case_dir/gh-axi.log" \
    "github-unmerged-fallback: the fallback view was not consulted"
  assert_grep 'the gh read failed and the gh-axi view could not prove the outcome either' \
    "$case_dir/stderr" \
    "github-unmerged-fallback: an unmerged fallback was treated as a readable outcome"
  assert_no_grep 'GitHub merge outcome was not successful' "$case_dir/stderr" \
    "github-unmerged-fallback: an unmerged fallback reached detailed outcome handling"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-unmerged-fallback: an unproved merge was reported as verified"
  pass "fm-pr-merge accepts only a proved merge from the gh-axi fallback"
}

test_github_unreadable_outcome_refusal_quotes_the_forge_output() {
  local case_dir rc
  case_dir=$(make_case github-unreadable-outcome-quotes-forge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8787878787878787878787878787878787878787
  printf '%s\n' 'will be added to the merge queue when all requirements are met' \
    > "$case_dir/github-merge-output"
  add_gh_axi_mock_view_fails "$case_dir"
  add_gh_mock_outcome_read_fails "$case_dir" 8787878787878787878787878787878787878787
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/74 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-unreadable-outcome-quotes-forge: an unreadable outcome must fail"
  assert_grep 'could not read the GitHub pull request outcome after the merge attempt' \
    "$case_dir/stderr" \
    "github-unreadable-outcome-quotes-forge: the unreadable outcome was not reported"
  assert_grep 'error: > will be added to the merge queue when all requirements are met' \
    "$case_dir/stderr" \
    "github-unreadable-outcome-quotes-forge: the forge's only evidence was discarded"
  ! grep -qxF 'will be added to the merge queue when all requirements are met' \
    "$case_dir/stderr" \
    || fail "github-unreadable-outcome-quotes-forge: forge text was emitted as the wrapper's own line"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-unreadable-outcome-quotes-forge: an unproved merge was reported as verified"
  assert_present "$case_dir/state/task-x1.check.sh" \
    "github-unreadable-outcome-quotes-forge: the attempted merge lost its merge poll"
  pass "fm-pr-merge quotes the forge output when it cannot read the outcome either"
}

test_github_failed_gh_read_falls_back_to_gh_axi() {
  local case_dir rc
  case_dir=$(make_case github-gh-read-falls-back)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 5151515151515151515151515151515151515151
  add_gh_mock_outcome_read_fails "$case_dir" 5151515151515151515151515151515151515151
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/63 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "github-gh-read-falls-back: a merge the gh-axi view proves must succeed"
  assert_grep 'pr view 63 --repo example/repo' "$case_dir/gh-axi.log" \
    "github-gh-read-falls-back: the gh-axi view was never consulted after gh's read failed"
  assert_grep 'verified: https://github.com/example/repo/pull/63 is merged' \
    "$case_dir/stdout" "github-gh-read-falls-back: the proven merge was not reported"
  assert_grep 'pr=https://github.com/example/repo/pull/63' "$case_dir/state/task-x1.meta" \
    "github-gh-read-falls-back: the merged PR was not recorded for teardown"
  pass "fm-pr-merge falls back to the gh-axi view when gh's read fails"
}

test_github_failed_merge_names_an_observed_landed_state() {
  local case_dir rc
  case_dir=$(make_case github-failed-merge-actually-landed)
  mkdir -p "$case_dir/wt"
  add_gh_mocks_merge_fails "$case_dir"
  write_github_outcome "$case_dir" MERGED true false main
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/64 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-failed-merge-actually-landed: the forge failure must still fail the wrapper"
  assert_grep 'error: pr merge failed' "$case_dir/stderr" \
    "github-failed-merge-actually-landed: the original forge error was masked"
  assert_grep 'state=MERGED, merged=true, isInMergeQueue=false' "$case_dir/stderr" \
    "github-failed-merge-actually-landed: the observed landed state was never named"
  assert_no_grep 'verified: ' "$case_dir/stdout" \
    "github-failed-merge-actually-landed: a failed merge command was reported as verified"
  assert_grep 'pr=https://github.com/example/repo/pull/64' "$case_dir/state/task-x1.meta" \
    "github-failed-merge-actually-landed: the landed PR lost its reference"
  pass "fm-pr-merge names a landed state hiding behind a failed GitHub merge command"
}

test_github_without_gh_still_uses_gh_axi_merge() {
  local case_dir ghless_path rc
  case_dir=$(make_case github-without-gh)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 4141414141414141414141414141414141414141
  rm "$case_dir/fakebin/gh"
  ghless_path="$case_dir/path-without-gh"
  mirror_path_without "$ghless_path" gh "$case_dir/fakebin"
  : > "$case_dir/gh-axi.log"

  set +e
  PATH="$ghless_path" run_pr_merge "$case_dir" task-x1 \
    https://github.com/example/repo/pull/60 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-without-gh: missing gh must refuse before recording"
  assert_grep 'merging a GitHub pull request requires gh on PATH' "$case_dir/stderr" \
    "github-without-gh: missing gh was not named"
  assert_no_grep 'pr=' "$case_dir/state/task-x1.meta" \
    "github-without-gh: pr= was recorded without gh"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "github-without-gh: a merge poll was armed without gh"
  pass "fm-pr-merge refuses a GitHub merge when gh is missing, before recording"
}

test_github_without_gh_failed_read_keeps_bookkeeping() {
  local case_dir ghless_path rc
  case_dir=$(make_case github-without-gh-read-fails)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 4141414141414141414141414141414141414141
  rm "$case_dir/fakebin/gh"
  ghless_path="$case_dir/path-without-gh"
  mirror_path_without "$ghless_path" gh "$case_dir/fakebin"
  : > "$case_dir/gh-axi.log"

  set +e
  PATH="$ghless_path" run_pr_merge "$case_dir" task-x1 \
    https://github.com/example/repo/pull/61 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-without-gh-read-fails: missing gh must refuse before recording"
  assert_grep 'merging a GitHub pull request requires gh on PATH' "$case_dir/stderr" \
    "github-without-gh-read-fails: missing gh was not named"
  assert_no_grep 'pr=' "$case_dir/state/task-x1.meta" \
    "github-without-gh-read-fails: pr= was recorded without gh"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "github-without-gh-read-fails: a merge poll was armed without gh"
  pass "fm-pr-merge refuses a GitHub merge when gh is missing rather than merging blind"
}

test_a_hanging_mock_turns_the_case_red_not_hung() {
  local case_dir rc started PR_MERGE_TIMEOUT=3
  case_dir=$(make_case hanging-mock)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c
  printf '#!/usr/bin/env bash\nsleep 300\n' > "$case_dir/fakebin/gh"
  started=$(date +%s)
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/128 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 124 "$rc" "hanging-mock: a stuck forge mock must end the run on the watchdog"
  [ $(( $(date +%s) - started )) -lt 60 ] || fail "hanging-mock: the watchdog did not bound the run"
  assert_grep 'watchdog: killed the merge after 3s' "$case_dir/stderr" \
    "hanging-mock: the watchdog did not say why the run ended"
  pass "a stuck mock turns a merge case red instead of hanging the suite"
}

test_github_zero_exit_queue_required_refuses_with_exact_retry() {
  local case_dir rc
  case_dir=$(make_case github-zero-exit-queue-required)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2121212121212121212121212121212121212121
  write_github_outcome "$case_dir" OPEN false false 'release/2026'
  printf 'merge_method=REBASE\n' > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/56 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-zero-exit-queue-required: an unproved merge must fail"
  assert_grep 'state=OPEN, merged=false, isInMergeQueue=false' "$case_dir/stderr" \
    "github-zero-exit-queue-required: refusal did not name the concrete observed state"
  assert_grep 'base branch release/2026 requires the merge queue' "$case_dir/stderr" \
    "github-zero-exit-queue-required: refusal did not name the queue requirement"
  assert_grep '--attended-override -- --auto --rebase' "$case_dir/stderr" \
    "github-zero-exit-queue-required: refusal did not name the exact compatible flags"
  assert_grep 'api --paginate repos/example/repo/rules/branches/release%2F2026' "$case_dir/gh.log" \
    "github-zero-exit-queue-required: queue rules were not read with pagination and encoded branch path"
  assert_logged_gh_merge "$case_dir" 56 example/repo --squash
  [ "$(grep -c '^pr merge ' "$case_dir/gh.log")" -eq 1 ] \
    || fail "github-zero-exit-queue-required: the wrapper attempted more than one merge"
  assert_no_grep --auto "$case_dir/gh.log" \
    "github-zero-exit-queue-required: queue flags were auto-applied to the attempted merge"
  assert_grep 'pr=https://github.com/example/repo/pull/56' "$case_dir/state/task-x1.meta" \
    "github-zero-exit-queue-required: the attempted merge lost its PR reference"
  assert_present "$case_dir/state/task-x1.check.sh" \
    "github-zero-exit-queue-required: the attempted merge did not leave its poll armed"
  pass "fm-pr-merge reports exact queue retry flags after a zero-exit false success"
}

test_github_closed_unqueued_outcome_omits_retry_flags() {
  local case_dir rc
  case_dir=$(make_case github-closed-unqueued)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2323232323232323232323232323232323232323
  write_github_outcome "$case_dir" CLOSED false false master
  printf 'merge_method=MERGE\n' > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/57 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-closed-unqueued: an unproved merge must fail"
  assert_grep 'state=CLOSED, merged=false, isInMergeQueue=false' "$case_dir/stderr" \
    "github-closed-unqueued: refusal did not name the concrete observed state"
  assert_no_grep 'requires the merge queue' "$case_dir/stderr" \
    "github-closed-unqueued: closed PR received unusable queue guidance"
  assert_no_grep '--attended-override -- --auto --merge' "$case_dir/stderr" \
    "github-closed-unqueued: closed PR received retry flags"
  assert_grep 'pr=https://github.com/example/repo/pull/57' "$case_dir/state/task-x1.meta" \
    "github-closed-unqueued: the attempted merge lost its PR reference"
  assert_present "$case_dir/state/task-x1.check.sh" \
    "github-closed-unqueued: the attempted merge did not leave its poll armed"
  pass "fm-pr-merge omits merge-queue retry guidance for a closed GitHub PR"
}

test_github_queued_outcome_is_verified() {
  local case_dir rc
  case_dir=$(make_case github-verified-queued)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 3030303030303030303030303030303030303030
  write_github_outcome "$case_dir" OPEN false true master
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/53 --attended-override -- --auto --merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "github-verified-queued: a queued PR should succeed"
  assert_grep 'verified: https://github.com/example/repo/pull/53 is queued' \
    "$case_dir/stdout" "github-verified-queued: success was not reported as queued"
  assert_no_grep 'merged:' "$case_dir/stdout" \
    "github-verified-queued: the forge CLI's unverified merged report leaked through"
  assert_grep 'pr=https://github.com/example/repo/pull/53' "$case_dir/state/task-x1.meta" \
    "github-verified-queued: the queued PR was not recorded for teardown"
  pass "fm-pr-merge accepts and accurately reports a GitHub merge-queue entry"
}

test_github_queue_required_refusal_names_retry_flags() {
  local case_dir rc
  case_dir=$(make_case github-queue-required)
  mkdir -p "$case_dir/wt"
  add_gh_mocks_merge_fails "$case_dir"
  write_github_outcome "$case_dir" OPEN false false master
  printf 'merge_method=MERGE\n' > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/54 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-queue-required: an incompatible direct merge must fail"
  assert_grep 'error: pr merge failed' "$case_dir/stderr" \
    "github-queue-required: the original forge failure was not preserved"
  assert_grep 'base branch master requires the merge queue' "$case_dir/stderr" \
    "github-queue-required: refusal did not name the queue requirement"
  grep -F -- '--attended-override -- --auto --merge' "$case_dir/stderr" >/dev/null \
    || fail "github-queue-required: refusal did not name the exact compatible flags"
  assert_logged_gh_merge "$case_dir" 54 example/repo --squash
  assert_present "$case_dir/state/task-x1.check.sh" \
    "github-queue-required: the failed forge call did not leave the merge poll armed"
  pass "fm-pr-merge explains how to retry with the required GitHub merge queue method"
}

test_github_agreeing_queue_rules_keep_retry_guidance() {
  local case_dir rc
  case_dir=$(make_case github-agreeing-queue-rules)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2424242424242424242424242424242424242424
  write_github_outcome "$case_dir" OPEN false false main
  printf 'merge_method=REBASE\nmerge_method=REBASE\n' > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/58 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-agreeing-queue-rules: an unproved merge must fail"
  assert_grep 'base branch main requires the merge queue' "$case_dir/stderr" \
    "github-agreeing-queue-rules: refusal did not name the queue requirement"
  assert_grep '--attended-override -- --auto --rebase' "$case_dir/stderr" \
    "github-agreeing-queue-rules: agreeing rules omitted exact retry flags"
  assert_no_grep 'exact retry flags are ambiguous' "$case_dir/stderr" \
    "github-agreeing-queue-rules: agreeing rules were reported as ambiguous"
  pass "fm-pr-merge aggregates agreeing merge-queue rules"
}

test_github_conflicting_queue_rules_report_ambiguity() {
  local case_dir rc
  case_dir=$(make_case github-conflicting-queue-rules)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2525252525252525252525252525252525252525
  write_github_outcome "$case_dir" OPEN false false main
  printf 'merge_method=MERGE\nmerge_method=SQUASH\nmerge_method=SQUASH\n' \
    > "$case_dir/github-rules"
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/gh.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/59 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "github-conflicting-queue-rules: an unproved merge must fail"
  assert_grep 'base branch main has conflicting merge queue methods (MERGE, SQUASH)' \
    "$case_dir/stderr" \
    "github-conflicting-queue-rules: conflicting methods were not named"
  assert_no_grep '--attended-override -- --auto --merge' "$case_dir/stderr" \
    "github-conflicting-queue-rules: an exact retry method was guessed"
  assert_no_grep '--attended-override -- --auto --squash' "$case_dir/stderr" \
    "github-conflicting-queue-rules: an exact retry method was guessed"
  assert_no_grep 'SQUASH, SQUASH' "$case_dir/stderr" \
    "github-conflicting-queue-rules: a repeated queue method was named twice"
  pass "fm-pr-merge reports ambiguity for conflicting merge-queue rules"
}

test_extra_merge_args_forwarded() {
  local case_dir rc
  case_dir=$(make_case extra-args)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2222222222222222222222222222222222222222
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/15 -- --squash --delete-branch \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "extra-args: branch deletion must be refused without --attended-override"
  assert_grep 'pass --attended-override only for an explicit captain instruction' "$case_dir/stderr" \
    "extra-args: refusal did not name --attended-override"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "extra-args: gh pr merge ran despite the denylist"

  case_dir=$(make_case extra-args-attended)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2222222222222222222222222222222222222222
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/15 \
    --attended-override -- --squash --delete-branch \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "extra-args-attended: attended override should merge"
  assert_logged_gh_merge "$case_dir" 15 example/repo --squash --delete-branch
  pass "fm-pr-merge refuses branch deletion unless --attended-override is passed"
}

test_missing_meta_refuses_before_merge() {
  local case_dir fakebin rc
  case_dir="$TMP_ROOT/missing-meta"
  fakebin="$case_dir/fakebin"
  mkdir -p "$case_dir/state" "$fakebin"
  add_gh_mocks "$case_dir" 3333333333333333333333333333333333333333
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" missing-x1 https://github.com/example/repo/pull/21 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "missing-meta: fm-pr-merge should refuse"
  assert_grep 'error: task metadata is unavailable' "$case_dir/stderr" \
    "missing-meta: refusal did not explain missing meta"
  [ ! -s "$case_dir/gh.log" ] || fail "missing-meta: gh pr merge was invoked"
  assert_absent "$case_dir/state/missing-x1.check.sh" \
    "missing-meta: fm-pr-check should not arm a poll for an unknown task"
  pass "fm-pr-merge refuses before merging when task meta is missing"
}

test_malformed_url_refuses_before_merge() {
  local case_dir rc
  case_dir=$(make_case malformed-url)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 4444444444444444444444444444444444444444
  : > "$case_dir/gh-axi.log"

  set +e
  # A near-miss GitLab URL: one namespace segment where a project needs at
  # least two. A well-formed merge request URL is merged now, so the refusal
  # has to be proven on a URL that genuinely does not parse.
  run_pr_merge "$case_dir" task-x1 'https://gitlab.com/example/-/merge_requests/1' \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 2 "$rc" "malformed-url: fm-pr-merge should refuse a malformed merge request URL"
  assert_grep 'error: invalid PR merge request' "$case_dir/stderr" \
    "malformed-url: refusal was not fixed and non-probing"
  assert_no_grep 'pr=https://gitlab.com/example/-/merge_requests/1' "$case_dir/state/task-x1.meta" \
    "malformed-url: malformed PR URL was recorded in meta"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "malformed-url: malformed PR URL armed a merge poll"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "malformed-url: gh-axi pr merge was invoked for a malformed URL"
  pass "fm-pr-merge refuses malformed PR URLs before calling gh-axi"
}

test_rejects_unsafe_url_segments_before_recording() {
  local case_dir rc
  case_dir=$(make_case unsafe-url-segment)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8888888888888888888888888888888888888888
  : > "$case_dir/gh-axi.log"

  set +e
  # shellcheck disable=SC2016  # Literal command substitution probes URL parsing safety.
  run_pr_merge "$case_dir" task-x1 'https://github.com/evil$(echo pwned)/repo/pull/7' \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "unsafe-url-segment: fm-pr-merge should refuse unsafe owner/repo characters"
  assert_grep 'PR URL must match https://github.com/<owner>/<repo>/pull/<number>' "$case_dir/stderr" \
    "unsafe-url-segment: refusal did not explain the expected URL shape"
  # shellcheck disable=SC2016  # Literal command substitution must not reach meta.
  assert_no_grep 'pr=https://github.com/evil$(echo pwned)/repo/pull/7' "$case_dir/state/task-x1.meta" \
    "unsafe-url-segment: unsafe PR URL was recorded in meta"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "unsafe-url-segment: unsafe PR URL armed a merge poll"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "unsafe-url-segment: gh-axi pr merge was invoked for an unsafe URL"
  pass "fm-pr-merge refuses unsafe PR URL segments before recording state"
}

test_repo_override_args_refuse_before_recording() {
  local case_dir rc
  case_dir=$(make_case repo-override)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 9999999999999999999999999999999999999999
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/right/repo/pull/5 -- --repo wrong/repo \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "repo-override: fm-pr-merge should refuse repo override flags"
  assert_grep 'extra merge arguments must not override the repository' "$case_dir/stderr" \
    "repo-override: refusal did not explain the repo override"
  assert_no_grep 'pr=https://github.com/right/repo/pull/5' "$case_dir/state/task-x1.meta" \
    "repo-override: PR URL was recorded before rejecting repo override"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "repo-override: repo override armed a merge poll"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "repo-override: gh-axi pr merge was invoked despite repo override"
  pass "fm-pr-merge refuses repo override args before recording state"
}

# A bundled short-option cluster carries -R without ever being exactly -R, and
# both CLIs expand it one character at a time, so the guard has to read the
# whole cluster. On GitLab that redirect names an instance, not only a
# repository, so it must refuse before anything is recorded or read.
test_bundled_repo_override_args_refuse_before_recording() {
  local case_dir rc
  case_dir=$(make_case bundled-repo-override)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" abababababababababababababababababababab
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/right/repo/pull/6 -- -dR wrong/repo \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "bundled-repo-override: fm-pr-merge should refuse a bundled repo override"
  assert_grep 'extra merge arguments must not override the repository' "$case_dir/stderr" \
    "bundled-repo-override: refusal did not explain the repo override"
  assert_no_grep 'pr=https://github.com/right/repo/pull/6' "$case_dir/state/task-x1.meta" \
    "bundled-repo-override: PR URL was recorded before rejecting the bundled repo override"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "bundled-repo-override: a bundled repo override armed a merge poll"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "bundled-repo-override: gh-axi pr merge was invoked despite the bundled repo override"

  case_dir=$(make_gitlab_case bundled-repo-override-gitlab)

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" -- -yR https://other.example/g/p \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "bundled-repo-override-gitlab: fm-pr-merge should refuse a bundled instance override"
  assert_grep 'extra merge arguments must not override the repository' "$case_dir/stderr" \
    "bundled-repo-override-gitlab: refusal did not explain the repo override"
  assert_no_grep "pr=$MR_URL" "$case_dir/state/task-x1.meta" \
    "bundled-repo-override-gitlab: the URL was recorded before rejecting the bundled override"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "bundled-repo-override-gitlab: a bundled override armed a merge poll"
  [ ! -s "$case_dir/glab.log" ] \
    || fail "bundled-repo-override-gitlab: glab was invoked despite the bundled override"

  # Only a cluster carrying the repository flag is refused: every other short
  # cluster is still the caller's business and still reaches the forge.
  case_dir=$(make_case bundled-non-repo-cluster)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" bcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbc
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/8 -- -d \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "bundled-non-repo-cluster: -d is branch deletion and must be refused"
  assert_grep 'pass --attended-override only for an explicit captain instruction' "$case_dir/stderr" \
    "bundled-non-repo-cluster: refusal did not name --attended-override"

  case_dir=$(make_case bundled-delete-attended)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" bcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbcbc
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/8 --attended-override -- -d \
    > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "bundled-delete-attended: attended override should merge"
  assert_logged_gh_merge "$case_dir" 8 example/repo --squash -d
  pass "fm-pr-merge refuses a bundled short-option repo override and refuses -d unless attended"
}

test_explicit_merge_method_not_overridden() {
  local case_dir
  case_dir=$(make_case explicit-merge-method)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 5555555555555555555555555555555555555555
  : > "$case_dir/gh-axi.log"

  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/22 -- --merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "explicit-merge-method: fm-pr-merge failed"

  assert_logged_gh_merge "$case_dir" 22 example/repo --merge
  pass "fm-pr-merge does not add default --squash when the caller passes an explicit merge method"
}

test_method_equals_merge_method_not_overridden() {
  local case_dir
  case_dir=$(make_case method-equals-merge-method)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 7777777777777777777777777777777777777777
  : > "$case_dir/gh-axi.log"

  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/23 -- --method=merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "method-equals-merge-method: fm-pr-merge failed"

  assert_logged_gh_merge "$case_dir" 23 example/repo --method=merge
  pass "fm-pr-merge respects --method=<value> as an explicit merge method"
}

test_parses_pr_url_for_gh_axi() {
  local case_dir
  case_dir=$(make_case url-parsing)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 6666666666666666666666666666666666666666
  : > "$case_dir/gh-axi.log"

  run_pr_merge "$case_dir" task-x1 https://github.com/my-org/my-repo/pull/126 \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "url-parsing: fm-pr-merge failed"

  assert_logged_gh_merge "$case_dir" 126 my-org/my-repo --squash
  pass "fm-pr-merge parses a GitHub PR URL into gh-axi number and --repo arguments"
}

test_gitlab_url_resolves_and_merges() {
  local case_dir rc merge_line
  case_dir=$(make_gitlab_case gitlab-merges)

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "gitlab-merges: a well-formed merge request URL should merge, not error"
  assert_grep "pr=$MR_URL" "$case_dir/state/task-x1.meta" \
    "gitlab-merges: pr= was not recorded before merging"
  assert_grep "GITLAB_HOST=$MR_HOST mr view 7 -R $MR_PROJECT_URL -F json" "$case_dir/glab.log" \
    "gitlab-merges: the pre-merge state was not read from the project URL"
  merge_line=$(glab_merge_line "$case_dir/glab.log")
  [ "$merge_line" = "GITLAB_HOST=$MR_HOST mr merge 7 -R $MR_PROJECT_URL --sha $MR_HEAD --yes" ] \
    || fail "gitlab-merges: unexpected merge invocation: '$merge_line'"
  assert_grep "successful pipeline at head $MR_HEAD" "$case_dir/stderr" \
    "gitlab-merges: the verified head was not reported"
  [ ! -s "$case_dir/gh-axi.log" ] || fail "gitlab-merges: a merge request reached the GitHub CLI"
  pass "fm-pr-merge merges a GitLab merge request through glab instead of refusing it"
}

test_gitlab_host_comes_from_the_url() {
  local case_dir rc host path project_url url
  host=gl.self-hosted.example
  path=deep/nested/group/project
  project_url="https://$host/$path"
  url="$project_url/-/merge_requests/31"
  case_dir=$(make_gitlab_case gitlab-host-from-url)

  set +e
  run_pr_merge "$case_dir" task-x1 "$url" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "gitlab-host-from-url: a self-hosted merge request should merge"
  assert_grep "GITLAB_HOST=$host mr view 31 -R $project_url -F json" "$case_dir/glab.log" \
    "gitlab-host-from-url: the read did not use the host from the URL"
  assert_grep "GITLAB_HOST=$host mr merge 31 -R $project_url" "$case_dir/glab.log" \
    "gitlab-host-from-url: the merge did not use the host from the URL"
  assert_no_grep 'gitlab.com' "$case_dir/glab.log" \
    "gitlab-host-from-url: a host was assumed instead of taken from the URL"
  assert_no_grep '<unset>' "$case_dir/glab.log" \
    "gitlab-host-from-url: glab was left to resolve the instance from its own default"
  pass "fm-pr-merge takes the GitLab instance from the URL rather than assuming one"
}

test_gitlab_imposes_no_merge_method() {
  local case_dir rc merge_line flag
  case_dir=$(make_gitlab_case gitlab-no-method)

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "gitlab-no-method: merge should succeed"
  merge_line=$(glab_merge_line "$case_dir/glab.log")
  for flag in --squash --rebase --merge --method; do
    case "$merge_line" in
      *"$flag"*) fail "gitlab-no-method: '$flag' was imposed on GitLab: '$merge_line'" ;;
    esac
  done
  pass "fm-pr-merge imposes no merge method on GitLab, leaving the project's own one"
}

test_gitlab_extra_args_forwarded() {
  local case_dir rc merge_line
  case_dir=$(make_gitlab_case gitlab-extra-args)

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" -- --remove-source-branch \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "gitlab-extra-args: source-branch deletion must be refused without --attended-override"
  assert_grep 'pass --attended-override only for an explicit captain instruction' "$case_dir/stderr" \
    "gitlab-extra-args: refusal did not name --attended-override"
  [ ! -s "$case_dir/glab.log" ] || fail "gitlab-extra-args: glab ran despite the denylist"

  case_dir=$(make_gitlab_case gitlab-extra-args-attended)
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" --attended-override -- --remove-source-branch \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 0 "$rc" "gitlab-extra-args-attended: attended override should merge"
  merge_line=$(glab_merge_line "$case_dir/glab.log")
  [ "$merge_line" = "GITLAB_HOST=$MR_HOST mr merge 7 -R $MR_PROJECT_URL --sha $MR_HEAD --yes --remove-source-branch" ] \
    || fail "gitlab-extra-args-attended: extra glab flags were not forwarded: '$merge_line'"
  pass "fm-pr-merge refuses GitLab source-branch deletion unless --attended-override is passed"
}

test_gitlab_merge_failure_propagates() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-merge-fails)
  : > "$case_dir/glab-merge-fails"

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "gitlab-merge-fails: a failing glab merge should not report success"
  assert_grep "pr=$MR_URL" "$case_dir/state/task-x1.meta" \
    "gitlab-merge-fails: pr= should already be recorded even though the merge failed"
  pass "fm-pr-merge propagates a real glab merge failure without silently succeeding"
}

# Each pre-merge condition, driven one at a time, so no condition can be
# carried by another. The refusal names that condition, no merge is attempted,
# and pr= is still recorded and the poll still armed exactly as the GitHub path
# leaves them when live verification or the gh merge fails.
test_gitlab_each_condition_refuses_independently() {
  local case_dir rc name expected spec
  set -- \
    "state|state=closed|state is \"closed\", not open" \
    "detail|detail=need_rebase|detailed_merge_status is \"need_rebase\", not mergeable" \
    "conflicts|conflicts=true|has_conflicts is \"true\", not false" \
    "discussions|discussions=false|blocking_discussions_resolved is \"false\", not true" \
    "pipeline-status|pipeline_status=failed|the head pipeline status is \"failed\", not success" \
    "pipeline-sha|pipeline_sha=$MR_STALE_HEAD|the head pipeline ran at \"$MR_STALE_HEAD\", not at the current head $MR_HEAD" \
    "no-pipeline|pipeline=null|the head pipeline status is \"none\", not success"
  for spec in "$@"; do
    name=${spec%%|*}
    expected=${spec##*|}
    spec=${spec#*|}
    case_dir=$(make_gitlab_case "gitlab-refuse-$name" "${spec%%|*}")

    set +e
    run_pr_merge "$case_dir" task-x1 "$MR_URL" \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e

    expect_code 1 "$rc" "gitlab-refuse-$name: fm-pr-merge should refuse"
    assert_grep "error: refusing to merge $MR_URL" "$case_dir/stderr" \
      "gitlab-refuse-$name: refusal did not name the merge request"
    assert_grep "$expected" "$case_dir/stderr" \
      "gitlab-refuse-$name: refusal did not name the failing condition"
    [ -z "$(glab_merge_line "$case_dir/glab.log")" ] \
      || fail "gitlab-refuse-$name: a merge was attempted despite the refusal"
    assert_grep "pr=$MR_URL" "$case_dir/state/task-x1.meta" \
      "gitlab-refuse-$name: a refusal should still leave the recorded PR reference"
    assert_present "$case_dir/state/task-x1.check.sh" \
      "gitlab-refuse-$name: a refusal should still leave the merge poll armed"
  done
  pass "fm-pr-merge refuses on each GitLab pre-merge condition independently"
}

test_gitlab_reports_every_failing_condition() {
  local case_dir rc expected
  case_dir=$(make_gitlab_case gitlab-refuse-all \
    state=closed detail=conflict conflicts=true discussions=false \
    pipeline_status=failed "pipeline_sha=$MR_STALE_HEAD")

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "gitlab-refuse-all: fm-pr-merge should refuse"
  for expected in \
    'state is "closed", not open' \
    'detailed_merge_status is "conflict", not mergeable' \
    'has_conflicts is "true", not false' \
    'blocking_discussions_resolved is "false", not true' \
    'the head pipeline status is "failed", not success' \
    "the head pipeline ran at \"$MR_STALE_HEAD\", not at the current head $MR_HEAD"
  do
    assert_grep "$expected" "$case_dir/stderr" \
      "gitlab-refuse-all: '$expected' was not reported"
  done
  pass "fm-pr-merge reports every failing GitLab condition, not only the first"
}

test_gitlab_stale_recorded_head_is_reported() {
  local case_dir rc merge_line
  case_dir=$(make_gitlab_case gitlab-stale-head)
  # The recorded head is what a rebase leaves behind. It is read before
  # fm-pr-check.sh rewrites the metadata, which drops a head it cannot resolve
  # for a GitLab task, so reading it afterwards would find nothing at all.
  printf 'pr_head=%s\n' "$MR_STALE_HEAD" >> "$case_dir/state/task-x1.meta"

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "gitlab-stale-head: the live head satisfies every condition, so it should merge"
  assert_grep "recorded head $MR_STALE_HEAD disagrees with the live head $MR_HEAD" \
    "$case_dir/stderr" "gitlab-stale-head: the stale recorded head was trusted silently"
  merge_line=$(glab_merge_line "$case_dir/glab.log")
  case "$merge_line" in
    *"--sha $MR_HEAD"*) : ;;
    *) fail "gitlab-stale-head: the merge was not bound to the live head: '$merge_line'" ;;
  esac
  assert_no_grep "pr_head=$MR_STALE_HEAD" "$case_dir/state/task-x1.meta" \
    "gitlab-stale-head: the recording step no longer drops an unresolvable GitLab head"
  pass "fm-pr-merge reports a stale recorded head and verifies the live one"
}

test_gitlab_unreadable_state_refuses() {
  local case_dir rc name
  for name in view-fails not-an-object split-value; do
    case_dir=$(make_gitlab_case "gitlab-unreadable-$name")
    case "$name" in
      view-fails) : > "$case_dir/glab-view-fails" ;;
      not-an-object) printf '[]\n' > "$case_dir/mr.json" ;;
      # A value carrying a newline splits into a line no field name matches, so
      # it must refuse rather than be truncated into a value a check accepts.
      split-value) write_mr_json "$case_dir/mr.json" 'state=opened\nnot-a-field' ;;
    esac

    set +e
    run_pr_merge "$case_dir" task-x1 "$MR_URL" \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e

    expect_code 1 "$rc" "gitlab-unreadable-$name: fm-pr-merge should refuse"
    assert_grep 'could not read the GitLab merge request state before merging' \
      "$case_dir/stderr" "gitlab-unreadable-$name: refusal did not name the unreadable state"
    [ -z "$(glab_merge_line "$case_dir/glab.log")" ] \
      || fail "gitlab-unreadable-$name: a merge was attempted on an unreadable state"
  done
  pass "fm-pr-merge refuses an unreadable GitLab merge request state rather than merging blind"
}

test_gitlab_invalid_head_refuses() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-invalid-head head=not-a-sha)

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "gitlab-invalid-head: fm-pr-merge should refuse"
  assert_grep 'could not read the GitLab merge request head commit before merging' \
    "$case_dir/stderr" "gitlab-invalid-head: refusal did not name the unreadable head"
  [ -z "$(glab_merge_line "$case_dir/glab.log")" ] \
    || fail "gitlab-invalid-head: a merge was bound to a head that is not a commit"
  pass "fm-pr-merge refuses a GitLab head commit it cannot validate"
}

test_gitlab_missing_tool_refuses_before_recording() {
  local case_dir rc tool other
  for tool in glab jq; do
    if [ "$tool" = glab ]; then other=jq; else other=glab; fi
    case_dir=$(make_gitlab_case "gitlab-no-$tool")
    mirror_path_without "$case_dir/no$tool" "$tool" "$case_dir/fakebin"
    # One tool absent, the other still answered by this case's own mock, so the
    # refusal names exactly one tool on a host that ships neither.
    PATH="$case_dir/no$tool" command -v "$other" >/dev/null 2>&1 \
      || fail "gitlab-no-$tool: the $tool-free search path lost the $other mock as well"

    set +e
    FM_ROOT_OVERRIDE="$ROOT" \
    FM_STATE_OVERRIDE="$case_dir/state" \
    FM_TEST_GH_AXI_LOG="$case_dir/gh-axi.log" \
    FM_TEST_GLAB_LOG="$case_dir/glab.log" \
    FM_TEST_GLAB_JSON="$case_dir/mr.json" \
    PATH="$case_dir/no$tool" \
      "$PR_MERGE" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e

    expect_code 1 "$rc" "gitlab-no-$tool: fm-pr-merge should refuse"
    assert_grep "error: merging a GitLab merge request requires $tool on PATH" \
      "$case_dir/stderr" "gitlab-no-$tool: refusal did not name the missing tool"
    assert_no_grep "pr=$MR_URL" "$case_dir/state/task-x1.meta" \
      "gitlab-no-$tool: a PR reference was recorded despite the missing tool"
    assert_absent "$case_dir/state/task-x1.check.sh" \
      "gitlab-no-$tool: a merge poll was armed despite the missing tool"
  done
  pass "fm-pr-merge refuses before recording anything when glab or jq is absent"
}

test_gitlab_head_override_args_refuse_before_recording() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-head-override)

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" -- --sha "$MR_STALE_HEAD" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "gitlab-head-override: fm-pr-merge should refuse a caller head override"
  assert_grep 'extra merge arguments must not override the head commit' "$case_dir/stderr" \
    "gitlab-head-override: refusal did not explain the head override"
  assert_no_grep "pr=$MR_URL" "$case_dir/state/task-x1.meta" \
    "gitlab-head-override: the URL was recorded before rejecting the head override"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "gitlab-head-override: a head override armed a merge poll"
  [ ! -s "$case_dir/glab.log" ] || fail "gitlab-head-override: glab was invoked despite the head override"
  pass "fm-pr-merge refuses a GitLab head override before recording state"
}

test_github_still_forwards_sha_arg() {
  local case_dir rc
  case_dir=$(make_case github-sha-arg)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" dddddddddddddddddddddddddddddddddddddddd
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/44 -- --sha abc123 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-sha-arg: a caller --sha must be refused on GitHub too"
  assert_grep 'extra merge arguments must not override the head commit' "$case_dir/stderr" \
    "github-sha-arg: refusal did not name the head override"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-sha-arg: gh pr merge ran despite the head override"
  pass "fm-pr-merge refuses a caller --sha on GitHub because the head comes from the live read"
}

# --- durable merge outcome ---------------------------------------------------
# A merge that lands must leave a record outside the merging agent's memory.
# bin/fm-merge-outcome-lib.sh owns where that record goes; these cases pin the
# behavior through the real merge entrypoint.

# make_home_case <name> [<route> [<parent-home>]]: a case dir whose home is a
# secondmate home bound to a parent, or a plain main home when no route is
# given. Echoes the case dir; the home is "$case_dir/home".
make_home_case() {
  local name=$1 route=${2:-} parent=${3:-} case_dir home
  case_dir=$(make_case "$name")
  home="$case_dir/home"
  mkdir -p "$home" "$case_dir/wt"
  if [ -n "$route" ]; then
    printf '%s\n' mate-x >"$home/.fm-secondmate-home"
    {
      printf 'schema=fm-secondmate-parent.v1\n'
      printf 'route=%s\n' "$route"
      [ "$route" != local ] || printf 'parent_home=%s\n' "$parent"
    } >"$home/.fm-secondmate-parent"
  fi
  printf '%s\n' "$case_dir"
}

parent_reply_lines() {  # <file> <url>
  grep -c -F "$2" "$1" 2>/dev/null || true
}

test_secondmate_merge_reports_upward_once() {
  local case_dir replies url
  url=https://github.com/example/repo/pull/61
  case_dir=$(make_home_case secondmate-merge-reports remote)
  add_gh_mocks "$case_dir" 5555555555555555555555555555555555555555
  : >"$case_dir/gh-axi.log"
  replies="$case_dir/state/parent-replies.status"

  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    >"$case_dir/stdout" 2>"$case_dir/stderr" || fail "secondmate-merge-reports: merge failed"

  assert_grep "done [key=merged-task-x1]: merged task-x1 $url" "$replies" \
    "secondmate-merge-reports: the landed PR was not reported upward"
  [ "$(grep -c 'merged-task-x1' "$replies")" -eq 1 ] \
    || fail "secondmate-merge-reports: one merge produced more than one upward merge line"
  # The merge path registers the PR first, and that registration publishes the
  # child's ready line on the same channel from fm-pr-check itself.
  assert_grep "done [key=child-pr-task-x1]: child task-x1 PR ready: $url" "$replies" \
    "secondmate-merge-reports: the registration's ready line was not reported upward"

  # The same merge again: the forge accepts it in this fixture, so only the
  # at-most-once contract can keep the parent from being told twice.
  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    >"$case_dir/stdout2" 2>"$case_dir/stderr2" || fail "secondmate-merge-reports: repeat merge failed"
  [ "$(grep -c 'merged-task-x1' "$replies")" -eq 1 ] \
    || fail "secondmate-merge-reports: a repeat merge of the same PR duplicated the upward line"
  [ "$(parent_reply_lines "$replies" "$url")" -eq 2 ] \
    || fail "secondmate-merge-reports: a repeat merge changed the upward lines: $(cat "$replies")"
  pass "a merge a secondmate home performs itself is reported upward exactly once"
}

test_secondmate_merge_reports_on_the_local_route() {
  local case_dir parent_status url
  url=https://github.com/example/repo/pull/62
  case_dir=$(make_home_case secondmate-merge-local local "$TMP_ROOT/secondmate-merge-local/parent")
  mkdir -p "$TMP_ROOT/secondmate-merge-local/parent/state"
  add_gh_mocks "$case_dir" 6666666666666666666666666666666666666666
  : >"$case_dir/gh-axi.log"
  parent_status="$TMP_ROOT/secondmate-merge-local/parent/state/mate-x.status"

  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    >"$case_dir/stdout" 2>"$case_dir/stderr" || fail "secondmate-merge-local: merge failed"

  assert_grep "done [key=merged-task-x1]: merged task-x1 $url" "$parent_status" \
    "secondmate-merge-local: the landed PR did not reach the parent home's channel"
  [ ! -e "$case_dir/state/parent-replies.status" ] \
    || fail "secondmate-merge-local: a local-route report also wrote the remote reply channel"
  pass "a locally routed secondmate home reports the landed PR into its parent's own channel"
}

test_failed_merge_reports_nothing() {
  local case_dir rc
  case_dir=$(make_home_case failed-merge-silent remote)
  add_gh_mocks_merge_fails "$case_dir"
  : >"$case_dir/gh-axi.log"

  set +e
  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/63 \
    >"$case_dir/stdout" 2>"$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "failed-merge-silent: a failed merge should propagate"
  # The registration's ready line is a fact of its own; only a merge line
  # would misreport the unlanded merge.
  assert_no_grep 'merged-task-x1' "$case_dir/state/parent-replies.status" \
    "failed-merge-silent: a merge that never landed was reported as landed"
  pass "a refused or failed merge reports no outcome"
}

test_gitlab_refusal_reports_nothing() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-refusal-silent state=merged)
  mkdir -p "$case_dir/home"
  printf '%s\n' mate-x >"$case_dir/home/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=remote\n' >"$case_dir/home/.fm-secondmate-parent"

  set +e
  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    >"$case_dir/stdout" 2>"$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "gitlab-refusal-silent: a refused GitLab merge should exit non-zero"
  # Registration succeeds before the later GitLab pre-merge refusal, so the
  # PR-ready fact is expected; only a merged outcome would be false.
  assert_no_grep 'merged-task-x1' "$case_dir/state/parent-replies.status" \
    "gitlab-refusal-silent: a refused merge request was reported as landed"
  pass "a GitLab merge refused before the forge call reports no outcome"
}

test_gitlab_merge_reports_upward() {
  local case_dir url
  case_dir=$(make_gitlab_case gitlab-merge-reports)
  mkdir -p "$case_dir/home"
  printf '%s\n' mate-x >"$case_dir/home/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=remote\n' >"$case_dir/home/.fm-secondmate-parent"
  url=$MR_URL

  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    >"$case_dir/stdout" 2>"$case_dir/stderr" || fail "gitlab-merge-reports: merge failed"

  assert_grep "done [key=merged-task-x1]: merged task-x1 $url" \
    "$case_dir/state/parent-replies.status" \
    "gitlab-merge-reports: a landed merge request was not reported upward"
  pass "a landed GitLab merge request is reported upward on the same channel"
}

test_queued_gitlab_merge_leaves_the_poll_armed() {
  local case_dir
  case_dir=$(make_gitlab_case queued-gitlab-merge)
  mkdir -p "$case_dir/home"
  : >"$case_dir/glab-stays-open"

  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    >"$case_dir/stdout" 2>"$case_dir/stderr" \
    || fail "queued-gitlab-merge: accepted merge command failed"

  assert_absent "$case_dir/state/.wake-queue" \
    "queued-gitlab-merge: a queued merge was reported as landed"
  [ -f "$case_dir/state/task-x1.check.sh" ] \
    || fail "queued-gitlab-merge: the merge poll was not left armed"
  [ ! -e "$case_dir/state/task-x1.pr-poll-merge-notified" ] \
    || fail "queued-gitlab-merge: a queued merge was marked as reported"
  pass "a queued GitLab merge stays silent and leaves confirmation to the armed poll"
}

test_main_home_merge_leaves_a_durable_wake() {
  local case_dir url
  url=https://github.com/example/repo/pull/64
  case_dir=$(make_home_case main-merge-wake)
  add_gh_mocks "$case_dir" 7777777777777777777777777777777777777777
  : >"$case_dir/gh-axi.log"

  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    >"$case_dir/stdout" 2>"$case_dir/stderr" || fail "main-merge-wake: merge failed"

  assert_grep "$url" "$case_dir/state/.wake-queue" \
    "main-merge-wake: a merge this home performed left no durable record naming the PR"
  [ "$(grep -c -F "$url" "$case_dir/state/.wake-queue")" -eq 1 ] \
    || fail "main-merge-wake: one merge produced more than one durable record"
  assert_absent "$case_dir/state/parent-replies.status" \
    "main-merge-wake: a main home wrote a parent reply channel it does not have"
  pass "a merge a main home performs itself leaves one durable wake naming the PR"
}

test_queued_github_merge_leaves_the_poll_armed() {
  local case_dir url
  url=https://github.com/example/repo/pull/66
  case_dir=$(make_home_case queued-github-merge)
  add_gh_mocks "$case_dir" 9999999999999999999999999999999999999999
  write_github_outcome "$case_dir" OPEN false true main
  : >"$case_dir/gh-axi.log"

  FM_TEST_GH_MERGE_STATE=open FM_TEST_HOME="$case_dir/home" \
    run_pr_merge "$case_dir" task-x1 "$url" \
      >"$case_dir/stdout" 2>"$case_dir/stderr" \
    || fail "queued-github-merge: accepted merge command failed"

  assert_absent "$case_dir/state/.wake-queue" \
    "queued-github-merge: a queued merge was reported as landed"
  [ -f "$case_dir/state/task-x1.check.sh" ] \
    || fail "queued-github-merge: the merge poll was not left armed"
  [ ! -e "$case_dir/state/task-x1.pr-poll-merge-notified" ] \
    || fail "queued-github-merge: a queued merge was marked as reported"
  pass "a queued GitHub merge stays silent and leaves confirmation to the armed poll"
}

test_distinct_merged_prs_keep_distinct_wakes() {
  local case_dir first_url second_url
  first_url=https://github.com/example/repo/pull/68
  second_url=https://github.com/example/repo/pull/69
  case_dir=$(make_home_case distinct-merge-wakes)
  add_gh_mocks "$case_dir" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  : >"$case_dir/gh-axi.log"

  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$first_url" \
    >"$case_dir/stdout-1" 2>"$case_dir/stderr-1" \
    || fail "distinct-merge-wakes: first merge failed"
  rm -f "$case_dir/state/task-x1.check.sh" \
    "$case_dir/state/task-x1.pr-poll" \
    "$case_dir/state/task-x1.pr-poll-registration"
  # Reused tasks re-bind through fm-pr-check before the next merge. Merge
  # refuses a URL that is not the recorded pr=, so drop the first PR identity.
  grep -vE '^(pr|pr_head)=' "$case_dir/state/task-x1.meta" \
    > "$case_dir/state/task-x1.meta.rebind"
  mv "$case_dir/state/task-x1.meta.rebind" "$case_dir/state/task-x1.meta"
  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$second_url" \
    >"$case_dir/stdout-2" 2>"$case_dir/stderr-2" \
    || fail "distinct-merge-wakes: second merge failed"

  [ "$(grep -c -F "$first_url" "$case_dir/state/.wake-queue")" -eq 1 ] \
    || fail "distinct-merge-wakes: first merge wake was missing or duplicated"
  [ "$(grep -c -F "$second_url" "$case_dir/state/.wake-queue")" -eq 1 ] \
    || fail "distinct-merge-wakes: second merge wake was missing or duplicated"
  FM_STATE_OVERRIDE="$case_dir/state" "$ROOT/bin/fm-wake-drain.sh" \
    >"$case_dir/drain.out" 2>"$case_dir/drain.err" \
    || fail "distinct-merge-wakes: wake drain failed"
  assert_grep "$first_url" "$case_dir/drain.out" \
    "distinct-merge-wakes: queue deduplication collapsed the first PR"
  assert_grep "$second_url" "$case_dir/drain.out" \
    "distinct-merge-wakes: queue deduplication collapsed the second PR"
  pass "distinct merged PRs for one task retain distinct captain-facing wakes"
}

test_uncommitted_marker_retry_is_never_silent() {
  local case_dir url count
  url=https://github.com/example/repo/pull/67
  case_dir=$(make_home_case uncommitted-wake-retry)
  add_gh_mocks "$case_dir" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  : >"$case_dir/gh-axi.log"
  cat >"$case_dir/fakebin/mv" <<'SH'
#!/usr/bin/env bash
case "${!#}" in
  *.pr-poll-merge-notified)
    if mkdir "$FM_TEST_MARKER_FAILURE.claim" 2>/dev/null; then
      exit 1
    fi
    ;;
esac
exec "$FM_TEST_REAL_MV" "$@"
SH
  chmod +x "$case_dir/fakebin/mv"
  export FM_TEST_MARKER_FAILURE="$case_dir/marker-failure"
  export FM_TEST_REAL_MV
  FM_TEST_REAL_MV=$(command -v mv)

  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    >"$case_dir/stdout-1" 2>"$case_dir/stderr-1" \
    || fail "uncommitted-wake-retry: landed merge was reported as failed"
  assert_grep 'could not record the outcome' "$case_dir/stderr-1" \
    "uncommitted-wake-retry: failed marker commit was not loud"
  [ -f "$case_dir/state/task-x1.check.sh" ] \
    || fail "uncommitted-wake-retry: failed commit disarmed the retry poll"
  count=$(grep -c -F "$url" "$case_dir/state/.wake-queue")
  [ "$count" -ge 1 ] \
    || fail "uncommitted-wake-retry: failed marker commit lost the durable outcome"
  [ ! -e "$case_dir/state/task-x1.pr-poll-merge-notified" ] \
    || fail "uncommitted-wake-retry: failed marker commit was treated as complete"

  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    >"$case_dir/stdout-2" 2>"$case_dir/stderr-2" \
    || fail "uncommitted-wake-retry: retry failed"
  unset FM_TEST_MARKER_FAILURE FM_TEST_REAL_MV
  count=$(grep -c -F "$url" "$case_dir/state/.wake-queue")
  [ "$count" -ge 1 ] \
    || fail "uncommitted-wake-retry: retry left the merge silent"
  [ -f "$case_dir/state/task-x1.pr-poll-merge-notified" ] \
    || fail "uncommitted-wake-retry: retry did not commit the canonical marker"
  pass "an uncommitted marker retry preserves at least one durable outcome"
}

test_secondmate_without_parent_binding_is_loud() {
  local case_dir rc url
  url=https://github.com/example/repo/pull/65
  case_dir=$(make_home_case unbound-secondmate)
  add_gh_mocks "$case_dir" 8888888888888888888888888888888888888888
  : >"$case_dir/gh-axi.log"
  # A secondmate identity with no parent binding: exactly the seeding gap that
  # let three real merges land in silence.
  printf '%s\n' mate-x >"$case_dir/home/.fm-secondmate-home"

  set +e
  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    >"$case_dir/stdout" 2>"$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "unbound-secondmate: the merge itself landed and must not be reported as failed"
  assert_grep 'could not report it upward' "$case_dir/stderr" \
    "unbound-secondmate: a merge that could not be reported upward said nothing about it"
  assert_absent "$case_dir/state/.wake-queue" \
    "unbound-secondmate: a secondmate home fell back to the main-home record"
  pass "a secondmate home that cannot report upward says so instead of merging in silence"
}

# One GitHub merge attempt for the validation cases below. Args: case_dir
# pr-number [merge args...]; leaves stdout, stderr, and rc in the case dir.
run_validation_case() {
  local case_dir=$1 number=$2 rc
  shift 2
  set +e
  run_pr_merge "$case_dir" task-x1 "https://github.com/example/repo/pull/$number" "$@" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  printf '%s\n' "$rc" > "$case_dir/rc"
}

test_validated_merge_names_the_proving_run() {
  local case_dir head=9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a
  case_dir=$(make_case validated-merge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  run_validation_case "$case_dir" 120
  expect_code 0 "$(cat "$case_dir/rc")" "validated-merge: a run at the exact head must merge"
  assert_grep "verified: no-mistakes run $NM_DEFAULT_RUN validated head $head of https://github.com/example/repo/pull/120" \
    "$case_dir/stderr" "validated-merge: the proving run was not named"
  assert_grep "axi status --run $NM_DEFAULT_RUN" "$case_dir/nm.log" \
    "validated-merge: the run record was never read from no-mistakes"
  assert_logged_gh_merge "$case_dir" 120 example/repo --squash
  pass "fm-pr-merge merges a no-mistakes PR whose exact head a passing run validated"
}

test_green_pr_without_a_validation_run_is_refused() {
  local case_dir head=9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b
  # No run anywhere: the status log names none and the local copy reports none.
  case_dir=$(make_case no-validation-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf 'done: PR https://github.com/example/repo/pull/121 checks green\n' \
    > "$case_dir/state/task-x1.status"
  run_validation_case "$case_dir" 121
  expect_code 1 "$(cat "$case_dir/rc")" "no-validation-run: a green PR with no run must be refused"
  assert_grep "refusing to merge https://github.com/example/repo/pull/121: no validation run is proven for its head $head" \
    "$case_dir/stderr" "no-validation-run: the refusal did not name the unproven head"
  assert_grep 'task task-x1 records no validation run id, and no-mistakes reports no run for its local copy' \
    "$case_dir/stderr" "no-validation-run: the missing evidence was not named"
  assert_grep 'attestation in the pull request body is not proof' "$case_dir/stderr" \
    "no-validation-run: the refusal did not rule out the PR-body attestation"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "no-validation-run: gh pr merge ran without a validation run"

  # A recorded run id the pipeline has no record for proves nothing either.
  case_dir=$(make_case unknown-validation-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  : > "$case_dir/nm-default-absent"
  run_validation_case "$case_dir" 121
  expect_code 1 "$(cat "$case_dir/rc")" "unknown-validation-run: a run id with no record must be refused"
  assert_grep "run $NM_DEFAULT_RUN could not be read from no-mistakes" "$case_dir/stderr" \
    "unknown-validation-run: the unreadable run was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "unknown-validation-run: gh pr merge ran on an unknown run"
  pass "fm-pr-merge refuses a green PR when no validation run exists for its head"
}

test_run_with_other_steps_skipped_still_merges() {
  local case_dir head=9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e
  case_dir=$(make_case lint-document-skipped-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_nm_run "$case_dir" "$NM_DEFAULT_RUN" fm/example-branch "$head" \
    https://github.com/example/repo/pull/128 lint=skipped document=skipped
  run_validation_case "$case_dir" 128
  expect_code 0 "$(cat "$case_dir/rc")" "lint-document-skipped-run: skipped lint and document must not refuse"
  assert_grep 'pr merge' "$case_dir/gh.log" "lint-document-skipped-run: gh pr merge did not run"
  pass "fm-pr-merge accepts a run whose lint and document steps were skipped"
}

test_run_at_an_older_head_is_refused() {
  local case_dir head=9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c old=1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d1d
  case_dir=$(make_case older-head-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_nm_run "$case_dir" "$NM_DEFAULT_RUN" fm/example-branch "$old" \
    https://github.com/example/repo/pull/122 ci=completed
  run_validation_case "$case_dir" 122
  expect_code 1 "$(cat "$case_dir/rc")" "older-head-run: a run at an older head must be refused"
  assert_grep "run $NM_DEFAULT_RUN validated head $old, not the pull request's current head $head" \
    "$case_dir/stderr" "older-head-run: the stale head was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "older-head-run: gh pr merge ran on an unvalidated head"
  pass "fm-pr-merge refuses a PR whose passing run validated an older head"
}

test_run_that_skipped_a_step_or_names_another_pr_is_refused() {
  local case_dir head=9d9d9d9d9d9d9d9d9d9d9d9d9d9d9d9d9d9d9d9d
  case_dir=$(make_case skipped-review-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_nm_run "$case_dir" "$NM_DEFAULT_RUN" fm/example-branch "$head" \
    https://github.com/example/repo/pull/123 review=skipped
  run_validation_case "$case_dir" 123
  expect_code 1 "$(cat "$case_dir/rc")" "skipped-review-run: a run that skipped review must be refused"
  assert_grep "run $NM_DEFAULT_RUN did not complete its review and test steps: review (skipped)" \
    "$case_dir/stderr" "skipped-review-run: the skipped step was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "skipped-review-run: gh pr merge ran without a review"

  case_dir=$(make_case skipped-test-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_nm_run "$case_dir" "$NM_DEFAULT_RUN" fm/example-branch "$head" \
    https://github.com/example/repo/pull/123 test=skipped
  run_validation_case "$case_dir" 123
  expect_code 1 "$(cat "$case_dir/rc")" "skipped-test-run: a run that skipped test must be refused"
  assert_grep "run $NM_DEFAULT_RUN did not complete its review and test steps: test (skipped)" \
    "$case_dir/stderr" "skipped-test-run: the skipped test step was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "skipped-test-run: gh pr merge ran without a test"

  case_dir=$(make_case failed-lint-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_nm_run "$case_dir" "$NM_DEFAULT_RUN" fm/example-branch "$head" \
    https://github.com/example/repo/pull/123 lint=failed
  run_validation_case "$case_dir" 123
  expect_code 1 "$(cat "$case_dir/rc")" "failed-lint-run: a run with a failed lint step must be refused"
  assert_grep "run $NM_DEFAULT_RUN has failed steps: lint (failed)" \
    "$case_dir/stderr" "failed-lint-run: the failed step was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "failed-lint-run: gh pr merge ran despite a failed step"

  case_dir=$(make_case run-without-test-step)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_nm_run "$case_dir" "$NM_DEFAULT_RUN" fm/example-branch "$head" \
    https://github.com/example/repo/pull/123 test=-
  run_validation_case "$case_dir" 123
  expect_code 1 "$(cat "$case_dir/rc")" "run-without-test-step: a record with no test step must be refused"
  assert_grep "run $NM_DEFAULT_RUN's record lists no review and test steps" "$case_dir/stderr" \
    "run-without-test-step: the missing step was not named"

  case_dir=$(make_case run-for-another-pr)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_nm_run "$case_dir" "$NM_DEFAULT_RUN" fm/example-branch "$head" \
    https://github.com/example/repo/pull/999
  run_validation_case "$case_dir" 123
  expect_code 1 "$(cat "$case_dir/rc")" "run-for-another-pr: another PR's run must be refused"
  assert_grep "run $NM_DEFAULT_RUN is for https://github.com/example/repo/pull/999, not https://github.com/example/repo/pull/123" \
    "$case_dir/stderr" "run-for-another-pr: the mismatched PR was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "run-for-another-pr: gh pr merge ran on another PR's run"
  pass "fm-pr-merge refuses a run that skipped a validation step or belongs to another PR"
}

test_local_copy_run_proves_the_head_without_a_recorded_id() {
  local case_dir head=9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e9e
  case_dir=$(make_case local-copy-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf 'done: PR https://github.com/example/repo/pull/124 checks green\n' \
    > "$case_dir/state/task-x1.status"
  printf '01TESTLOCALRUN\n' > "$case_dir/nm-local-run"
  write_nm_run "$case_dir" 01TESTLOCALRUN fm/example-branch "$head" \
    https://github.com/example/repo/pull/124
  run_validation_case "$case_dir" 124
  expect_code 0 "$(cat "$case_dir/rc")" "local-copy-run: the local copy's passing run must prove the head"
  assert_grep "$case_dir/wt|axi status" "$case_dir/nm.log" \
    "local-copy-run: no-mistakes was not asked from the task's local copy"
  assert_grep "verified: no-mistakes run 01TESTLOCALRUN validated head $head" "$case_dir/stderr" \
    "local-copy-run: the local copy's run was not named"
  assert_logged_gh_merge "$case_dir" 124 example/repo --squash
  pass "fm-pr-merge finds the validating run from the task's local copy when none is recorded"
}

# REGRESSION (PR 88, 2026-09-23): a status line naming this pull request AND a
# run must still yield that run's id when the line carries trailing prose past
# the `run=<id>` token with no separating space, exactly as the worker's
# mandated ready line does: `done: PR <url> checks green run=<id>; loaded
# slow-composer 15/15 ...`. Before the fix, the trailing `;` made the extracted
# token fail fm_validation_run_id_valid, so the newer run never became a
# candidate and only an older, wrong-head run was tried - reproducing the
# refusal firstmate hit merging PR 88.
test_run_id_with_trailing_text_on_the_ready_line_still_proves_the_head() {
  local case_dir head=8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a
  local old_head=8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b
  local url=https://github.com/example/repo/pull/200
  case_dir=$(make_case trailing-text-ready-line)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf '%s\n%s\n' \
    "done: PR $url checks green run=01OLDRUN" \
    "done: PR $url checks green run=01NEWRUN; loaded slow-composer 15/15" \
    > "$case_dir/state/task-x1.status"
  write_nm_run "$case_dir" 01OLDRUN fm/example-branch "$old_head" "$url"
  write_nm_run "$case_dir" 01NEWRUN fm/example-branch "$head" "$url"
  run_validation_case "$case_dir" 200
  expect_code 0 "$(cat "$case_dir/rc")" \
    "trailing-text-ready-line: the newer run's id must still be read past trailing prose"
  assert_grep "verified: no-mistakes run 01NEWRUN validated head $head of $url" \
    "$case_dir/stderr" "trailing-text-ready-line: the newer run was not named as proof"
  assert_logged_gh_merge "$case_dir" 200 example/repo --squash
  pass "fm-pr-merge reads a run=<id> token beside the PR regardless of trailing text"
}

# The same trailing-text failure, but for a run id reported on a line that
# does NOT name this pull request - the "every other id in the log" tier.
# Both tiers read every field through the same extraction, so this is red on
# the same mutant as the test above and must recover the same way.
test_run_id_with_trailing_text_in_the_unbound_tier_still_proves_the_head() {
  local case_dir head=8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c
  local url=https://github.com/example/repo/pull/201
  case_dir=$(make_case trailing-text-unbound-tier)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf 'done: run=01OTHERTIERRUN; loaded slow-composer 15/15\n' \
    > "$case_dir/state/task-x1.status"
  write_nm_run "$case_dir" 01OTHERTIERRUN fm/example-branch "$head" "$url"
  run_validation_case "$case_dir" 201
  expect_code 0 "$(cat "$case_dir/rc")" \
    "trailing-text-unbound-tier: an unbound line's run id must still be read past trailing prose"
  assert_grep "verified: no-mistakes run 01OTHERTIERRUN validated head $head of $url" \
    "$case_dir/stderr" "trailing-text-unbound-tier: the run was not named as proof"
  assert_logged_gh_merge "$case_dir" 201 example/repo --squash
  pass "fm-pr-merge reads a run=<id> token in the unbound tier regardless of trailing text"
}

# REGRESSION (sixth pull request of a lane): the ready line carried a CI
# provider's run id instead of the pipeline's own, and six other pull requests'
# run ids sat in the log, so the candidate cap was spent before the local copy's
# current run - the one that validated this head - was ever read.
# Red by name on this mutant: bin/fm-validation-receipt-lib.sh lists the
# unbound status-log ids before the local copy's run in
# fm_validation_run_candidates.
test_local_copy_run_is_read_before_other_pull_requests_run_ids() {
  local case_dir head=6c6c6c6c6c6c6c6c6c6c6c6c6c6c6c6c6c6c6c6c i
  local url=https://github.com/example/repo/pull/160
  case_dir=$(make_case local-copy-before-unbound)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  : > "$case_dir/state/task-x1.status"
  for i in 1 2 3 4 5 6 7; do
    printf 'done: PR https://github.com/example/repo/pull/16%s checks green run=01TESTEARLIER%s\n' \
      "$i" "$i" >> "$case_dir/state/task-x1.status"
  done
  printf 'done: PR %s checks green run=25813440912\n' "$url" >> "$case_dir/state/task-x1.status"
  printf '01TESTCURRENTRUN\n' > "$case_dir/nm-local-run"
  write_nm_run "$case_dir" 01TESTCURRENTRUN fm/example-branch "$head" "$url"
  : > "$case_dir/nm-default-absent"
  run_validation_case "$case_dir" 160
  expect_code 0 "$(cat "$case_dir/rc")" \
    "local-copy-before-unbound: the local copy's run must be read within the candidate cap"
  assert_grep "verified: no-mistakes run 01TESTCURRENTRUN validated head $head of $url" \
    "$case_dir/stderr" "local-copy-before-unbound: the local copy's run was not named as proof"
  assert_logged_gh_merge "$case_dir" 160 example/repo --squash
  pass "fm-pr-merge reads the local copy's run before other pull requests' run ids"
}

# REGRESSION check: a lane parked on a different branch has its own current
# run listed under the real CLI's "no run on this branch" shape (a
# current_branch/runs_on_current_branch/count/runs[]/help[] table, no
# top-level id: scalar), not under an id: field of its own. This must not be
# misread as a run for the task's own pull request.
test_local_copy_other_branch_status_is_not_misattributed() {
  local case_dir head=8d8d8d8d8d8d8d8d8d8d8d8d8d8d8d8d8d8d8d8d
  case_dir=$(make_case local-copy-other-branch)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf 'done: PR https://github.com/example/repo/pull/202 checks green\n' \
    > "$case_dir/state/task-x1.status"
  cat > "$case_dir/nm-other-branch-status" <<'EOF'
current_branch: fm/some-other-branch
runs_on_current_branch: 0
count: 2 of 40 total
runs[2]{id,branch,status,head,pr}:
  "01SOMEOTHERID",fm/some-other-branch,completed,aaaaaaa,"https://github.com/example/repo/pull/999"
  "01ANOTHERID",fm/some-other-branch,failed,bbbbbbb,""
help[2]: "Run no-mistakes axi run --intent \"the user's goal\" --yes to validate the current branch",No run exists for this branch; every run listed above is on another branch - inspect one deliberately with `no-mistakes axi status --run <id>`
EOF
  run_validation_case "$case_dir" 202
  expect_code 1 "$(cat "$case_dir/rc")" \
    "local-copy-other-branch: a lane parked on another branch must not prove this pull request"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "local-copy-other-branch: gh pr merge ran on a run from another branch's status listing"
  assert_grep "no validation run is proven for its head $head" "$case_dir/stderr" \
    "local-copy-other-branch: the refusal did not name the unproven head"
  pass "fm-pr-merge reads the local copy's other-branch status listing correctly, proving nothing from it"
}

# The receipt fm-pr-check.sh captures for a bound pull request must refresh
# when a same-URL re-registration reports a newer run beside it, even when the
# head is unchanged (the worker can re-validate the same commit under a new
# run id). Before the fix, the "cost nothing" fast path returned as soon as
# the receipt's stored head matched the current head, never looking at the log
# again, so the receipt stayed pinned to the superseded run.
test_same_url_reregistration_refreshes_the_receipt_to_a_newer_run() {
  local case_dir head=8e8e8e8e8e8e8e8e8e8e8e8e8e8e8e8e8e8e8e8e
  local url=https://github.com/example/repo/pull/203
  local early=01EARLYRUN later=01LATERRUN
  case_dir=$(make_case reregistration-refreshes-receipt)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf 'done: PR %s checks green run=%s\n' "$url" "$early" \
    > "$case_dir/state/task-x1.status"
  write_nm_run "$case_dir" "$early" fm/example-branch "$head" "$url"

  run_pr_check "$case_dir" task-x1 "$url" > "$case_dir/check1.out" 2> "$case_dir/check1.err" \
    || fail "reregistration-refreshes-receipt: binding the pull request failed"
  assert_grep "recorded: no-mistakes run $early validated head $head of $url" \
    "$case_dir/check1.err" "reregistration-refreshes-receipt: the first capture did not name the run"
  [ "$(receipt_binding "$case_dir")" = "$head fm/example-branch $early" ] \
    || fail "reregistration-refreshes-receipt: the receipt did not bind the head to the first run"

  printf 'done: PR %s checks green run=%s\n' "$url" "$later" \
    >> "$case_dir/state/task-x1.status"
  write_nm_run "$case_dir" "$later" fm/example-branch "$head" "$url"

  run_pr_check "$case_dir" task-x1 "$url" > "$case_dir/check2.out" 2> "$case_dir/check2.err" \
    || fail "reregistration-refreshes-receipt: re-registering the pull request failed"
  assert_grep "recorded: no-mistakes run $later validated head $head of $url" \
    "$case_dir/check2.err" "reregistration-refreshes-receipt: the re-registration did not name the newer run"
  [ "$(receipt_binding "$case_dir")" = "$head fm/example-branch $later" ] \
    || fail "reregistration-refreshes-receipt: the receipt did not refresh to the newer run"
  pass "fm-pr-check refreshes the validation receipt when a same-URL re-registration reports a newer run"
}

# One fm-pr-check.sh run in a merge case's sandbox, so a case can bind a pull
# request exactly the way firstmate does before a merge and get the validation
# receipt that binding captures. Args: case_dir [fm-pr-check.sh args...]
run_pr_check() {
  local case_dir=$1; shift
  FM_ROOT_OVERRIDE="$ROOT" \
  FM_HOME="${FM_TEST_HOME:-$case_dir/home}" \
  FM_STATE_OVERRIDE="$case_dir/state" \
  FM_TEST_GH_AXI_LOG="$case_dir/gh-axi.log" \
  FM_TEST_GH_LOG="$case_dir/gh.log" \
  FM_TEST_GH_OUTCOME="$case_dir/github-outcome" \
  FM_TEST_GH_RULES="$case_dir/github-rules" \
  FM_TEST_GH_VIEW_JSON="$case_dir/github-view.json" \
  FM_TEST_GH_HEAD="$case_dir/github-head" \
  FM_TEST_GLAB_LOG="$case_dir/glab.log" \
  FM_TEST_GLAB_JSON="$case_dir/mr.json" \
  FM_TEST_NM_DIR="$case_dir" \
  FM_TEST_NM_DEFAULT_RUN="$NM_DEFAULT_RUN" \
  FM_TEST_NM_RECORD="$NM_RECORD" \
  HOME="${FM_TEST_USER_HOME:-$case_dir/user-home}" \
  PATH="$case_dir/fakebin:$PATH" \
    "$ROOT/bin/fm-pr-check.sh" "$@"
}

# The receipt a case captured, as "<head> <branch> <run>", or nothing.
receipt_binding() {
  local record=$1/state/task-x1.validation-receipt
  [ -f "$record" ] || return 0
  awk 'NR==6{h=$0} NR==7{b=$0} NR==8{printf "%s %s %s", h, b, $0}' "$record"
}

# REGRESSION 1 (retention): a pull request validated earlier in the same lane is
# still merge-provable after two later runs have completed for other pull
# requests and the pipeline has stopped answering for its own run.
# Red by name on either of these mutants:
#   - bin/fm-pr-check.sh does not capture the receipt when it binds the PR;
#   - bin/fm-pr-merge.sh does not fall back to the receipt.
test_earlier_pr_still_merges_after_later_runs_evict_its_record() {
  local case_dir head=7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a
  local url=https://github.com/example/repo/pull/140
  local early=01TESTEARLYRUN later=01TESTLATERRUN latest=01TESTLATESTRUN
  case_dir=$(make_case earlier-pr-after-eviction)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf 'done: PR %s checks green run=%s\n' "$url" "$early" \
    > "$case_dir/state/task-x1.status"
  write_nm_run "$case_dir" "$early" fm/example-branch "$head" "$url"
  : > "$case_dir/nm-default-absent"

  run_pr_check "$case_dir" task-x1 "$url" > "$case_dir/check.out" 2> "$case_dir/check.err" \
    || fail "earlier-pr-after-eviction: binding the pull request failed"
  assert_grep "recorded: no-mistakes run $early validated head $head of $url" \
    "$case_dir/check.err" "earlier-pr-after-eviction: the capture did not name the proving run"
  [ "$(receipt_binding "$case_dir")" = "$head fm/example-branch $early" ] \
    || fail "earlier-pr-after-eviction: the receipt did not bind the head to the run that validated it"

  # The lane ships two more pull requests. The shared pipeline keeps only its
  # two newest run records, so nothing answers for the early run any more.
  write_nm_run "$case_dir" "$later" fm/later-branch \
    1111111111111111111111111111111111111111 https://github.com/example/repo/pull/141
  write_nm_run "$case_dir" "$latest" fm/latest-branch \
    2222222222222222222222222222222222222222 https://github.com/example/repo/pull/142
  rm -f "$case_dir/nm-run-$early"

  run_validation_case "$case_dir" 140
  expect_code 0 "$(cat "$case_dir/rc")" \
    "earlier-pr-after-eviction: a head the pipeline validated must stay merge-provable"
  assert_grep "axi status --run $early" "$case_dir/nm.log" \
    "earlier-pr-after-eviction: the receipt answered without re-reading the pipeline's own record"
  assert_grep "no-mistakes run $early validated head $head of $url, proven by the durable validation receipt" \
    "$case_dir/stderr" "earlier-pr-after-eviction: the receipt was not named as the evidence"
  assert_logged_gh_merge "$case_dir" 140 example/repo --squash
  pass "fm-pr-merge merges an earlier PR from a receipt once the pipeline stops answering for its run"
}

# REGRESSION 2 (reachability): a pull request whose task records a stale run id
# from an earlier pull request, and whose recorded local copy sits on another
# branch, is still merge-provable at its own validated head - with no receipt,
# as every task bound before this contract shipped.
# Red by name on this mutant: bin/fm-validation-receipt-lib.sh resolves the run
# id from the last run= token in the whole status log plus the local copy,
# instead of preferring the ids the ready line reported beside THIS pull
# request.
test_stale_run_pointer_and_wandering_local_copy_still_prove_the_head() {
  local case_dir head=7b7b7b7b7b7b7b7b7b7b7b7b7b7b7b7b7b7b7b7b i
  local url=https://github.com/example/repo/pull/150
  local mine=01TESTMINERUN
  case_dir=$(make_case stale-run-pointer)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"

  # This pull request's own ready line, then enough later lines that a scan
  # which merely walked run= tokens newest-first would never reach it.
  printf 'done: PR %s checks green run=%s\n' "$url" "$mine" \
    > "$case_dir/state/task-x1.status"
  for i in 1 2 3 4 5 6; do
    printf 'done: PR https://github.com/example/repo/pull/15%s checks green run=01TESTOTHER%s\n' \
      "$i" "$i" >> "$case_dir/state/task-x1.status"
    write_nm_run "$case_dir" "01TESTOTHER$i" "fm/other-branch-$i" \
      "$(printf '3%.0s' 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9)$i" \
      "https://github.com/example/repo/pull/15$i"
  done
  write_nm_run "$case_dir" "$mine" fm/example-branch "$head" "$url"

  # The recorded local copy is checked out on another branch, so the pipeline
  # answers there for that branch's run rather than for this pull request's.
  printf '01TESTWANDERED\n' > "$case_dir/nm-local-run"
  write_nm_run "$case_dir" 01TESTWANDERED fm/wandered-branch \
    4444444444444444444444444444444444444444 https://github.com/example/repo/pull/199
  : > "$case_dir/nm-default-absent"

  run_validation_case "$case_dir" 150
  expect_code 0 "$(cat "$case_dir/rc")" \
    "stale-run-pointer: the run reported beside this PR must still prove its head"
  assert_grep "verified: no-mistakes run $mine validated head $head of $url" \
    "$case_dir/stderr" "stale-run-pointer: the PR's own run was not the proving evidence"
  # This task was bound before receipts existed, so the pipeline's own record
  # has to be what proves it; the merge's own re-binding must not be the reason.
  assert_no_grep 'durable validation receipt' "$case_dir/stderr" \
    "stale-run-pointer: a receipt answered where the pipeline's own record had to"
  assert_logged_gh_merge "$case_dir" 150 example/repo --squash
  pass "fm-pr-merge reaches a PR's own run past a stale pointer and a wandering local copy"
}

# The receipt is weaker evidence than the record and must never outrank it.
# Two ways it must lose: the record still answers and does not prove the head,
# and the head moved past what the receipt binds.
test_receipt_never_overrules_a_record_that_still_answers() {
  local case_dir head=7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c
  local moved=5555555555555555555555555555555555555555
  local url=https://github.com/example/repo/pull/160
  local run=01TESTCONTRARUN
  case_dir=$(make_case receipt-contradicted)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf 'done: PR %s checks green run=%s\n' "$url" "$run" \
    > "$case_dir/state/task-x1.status"
  write_nm_run "$case_dir" "$run" fm/example-branch "$head" "$url"
  : > "$case_dir/nm-default-absent"
  run_pr_check "$case_dir" task-x1 "$url" >/dev/null 2>&1 \
    || fail "receipt-contradicted: binding the pull request failed"
  [ -f "$case_dir/state/task-x1.validation-receipt" ] \
    || fail "receipt-contradicted: no receipt was captured to contradict"

  # Same head, but the pipeline's own record for that run no longer proves it.
  write_nm_run "$case_dir" "$run" fm/example-branch "$head" "$url" review=skipped
  run_validation_case "$case_dir" 160
  expect_code 1 "$(cat "$case_dir/rc")" \
    "receipt-contradicted: a receipt must not merge past a record that still answers"
  assert_grep "run $run did not complete its review and test steps: review (skipped)" \
    "$case_dir/stderr" "receipt-contradicted: the record's own verdict was not reported"
  assert_grep "durable validation receipt names run $run, whose own record the pipeline still answers for" \
    "$case_dir/stderr" "receipt-contradicted: the refusal did not say why the receipt was not used"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "receipt-contradicted: gh pr merge ran on a head only a receipt covered"

  # The record is gone entirely, but the head has moved past what the receipt
  # binds, so the receipt covers a commit nothing validated.
  rm -f "$case_dir/nm-run-$run"
  write_github_live_json "$case_dir" "$moved"
  run_validation_case "$case_dir" 160
  expect_code 1 "$(cat "$case_dir/rc")" \
    "receipt-moved-head: a receipt must not merge a head it does not bind"
  assert_grep "durable validation receipt binds head $head, not the pull request's current head $moved" \
    "$case_dir/stderr" "receipt-moved-head: the receipt's stale binding was not reported"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "receipt-moved-head: gh pr merge ran on a head no run validated"
  pass "fm-pr-merge never lets a durable receipt outrank or outlive the record"
}

# A validation receipt is firstmate's own private record, so anything that is
# not one exactly proves nothing at all. Every shape is checked where the
# receipt is the only evidence left - the pipeline answers for no run - so a
# shape wrongly accepted would merge a head on the strength of that file alone,
# and the intact control proves the other shapes are not passing vacuously.
test_a_tampered_receipt_proves_nothing() {
  local case_dir head=7d7d7d7d7d7d7d7d7d7d7d7d7d7d7d7d7d7d7d7d
  local url=https://github.com/example/repo/pull/170 record shape
  local injected="$TMP_ROOT/receipt-injection"

  for shape in intact truncated extra-line wrong-version foreign-pr bad-head \
    injected-run world-readable; do
    case_dir=$(make_case "tampered-receipt-$shape")
    mkdir -p "$case_dir/wt"
    add_gh_mocks "$case_dir" "$head"
    printf 'done: PR %s checks green run=01TESTGONERUN\n' "$url" \
      > "$case_dir/state/task-x1.status"
    : > "$case_dir/nm-default-absent"
    record="$case_dir/state/task-x1.validation-receipt"
    printf '%s\n' fm-validation-receipt-v1 github github.com example/repo 170 \
      "$head" fm/example-branch 01TESTGONERUN > "$record"
    case "$shape" in
      truncated)     sed '$d' "$record" > "$record.new"; mv "$record.new" "$record" ;;
      extra-line)    printf 'trailing\n' >> "$record" ;;
      wrong-version) sed '1s/.*/fm-validation-receipt-v2/' "$record" > "$record.new"
                     mv "$record.new" "$record" ;;
      foreign-pr)    sed '5s/.*/999/' "$record" > "$record.new"; mv "$record.new" "$record" ;;
      bad-head)      sed '6s/.*/not-a-commit/' "$record" > "$record.new"
                     mv "$record.new" "$record" ;;
      injected-run)  sed "8s|.*|01TEST;touch $injected|" "$record" > "$record.new"
                     mv "$record.new" "$record" ;;
    esac
    chmod 0600 "$record"
    [ "$shape" != world-readable ] || chmod 0644 "$record"

    run_validation_case "$case_dir" 170
    if [ "$shape" = intact ]; then
      expect_code 0 "$(cat "$case_dir/rc")" \
        "tampered-receipt: the intact control must merge, or every shape below passes vacuously"
      assert_grep 'proven by the durable validation receipt' "$case_dir/stderr" \
        "tampered-receipt: the intact control did not merge on the receipt"
      continue
    fi
    expect_code 1 "$(cat "$case_dir/rc")" \
      "tampered-receipt: a $shape receipt must prove nothing"
    assert_grep "refusing to merge $url: no validation run is proven for its head $head" \
      "$case_dir/stderr" "tampered-receipt: a $shape receipt did not refuse for want of proof"
    assert_no_grep 'pr merge' "$case_dir/gh.log" \
      "tampered-receipt: gh pr merge ran on a $shape receipt"
  done
  assert_absent "$injected" "tampered-receipt: receipt bytes reached a shell"
  pass "fm-pr-merge treats anything but an exact validation receipt as no evidence"
}

test_unvalidated_waiver_is_explicit_and_attended_only() {
  local case_dir head=9f9f9f9f9f9f9f9f9f9f9f9f9f9f9f9f9f9f9f9f
  # --attended-override is what a merge-queue retry hint asks for, so it must
  # never waive validation.
  case_dir=$(make_case attended-override-no-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  : > "$case_dir/nm-default-absent"
  run_validation_case "$case_dir" 125 --attended-override
  expect_code 1 "$(cat "$case_dir/rc")" "attended-override-no-run: --attended-override must not waive validation"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "attended-override-no-run: gh pr merge ran without a run"

  case_dir=$(make_case unvalidated-waiver)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  : > "$case_dir/nm-default-absent"
  run_validation_case "$case_dir" 125 --unvalidated
  expect_code 0 "$(cat "$case_dir/rc")" "unvalidated-waiver: an explicit waiver must merge"
  assert_grep 'merging on the explicit captain instruction passed as --unvalidated' "$case_dir/stderr" \
    "unvalidated-waiver: the waiver was not announced"
  assert_logged_gh_merge "$case_dir" 125 example/repo --squash

  case_dir=$(make_case unvalidated-waiver-away)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  : > "$case_dir/nm-default-absent"
  write_away_record "$case_dir" --grant task-x1
  run_validation_case "$case_dir" 125 --unvalidated
  expect_code 2 "$(cat "$case_dir/rc")" "unvalidated-waiver-away: the waiver must be refused while away"
  assert_grep '--unvalidated is attended-only' "$case_dir/stderr" \
    "unvalidated-waiver-away: the refusal did not name attended-only"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "unvalidated-waiver-away: gh pr merge ran while away"
  pass "fm-pr-merge waives validation only on an explicit attended --unvalidated"
}

test_direct_pr_merges_only_on_an_explicit_instruction() {
  local case_dir head=8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a8a
  case_dir=$(make_case direct-pr-standing)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  sed 's/^mode=no-mistakes$/mode=direct-PR/' "$case_dir/state/task-x1.meta" > "$case_dir/meta.new"
  printf 'yolo=on\n' >> "$case_dir/meta.new"
  mv "$case_dir/meta.new" "$case_dir/state/task-x1.meta"
  run_validation_case "$case_dir" 126
  expect_code 1 "$(cat "$case_dir/rc")" "direct-pr-standing: standing authority must not merge a direct-PR PR"
  assert_grep 'task task-x1 ships direct-PR, so no validation run stands behind it' "$case_dir/stderr" \
    "direct-pr-standing: the refusal did not explain the unvalidated mode"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "direct-pr-standing: gh pr merge ran under standing authority"

  case_dir=$(make_case direct-pr-attended)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  sed 's/^mode=no-mistakes$/mode=direct-PR/' "$case_dir/state/task-x1.meta" > "$case_dir/meta.new"
  mv "$case_dir/meta.new" "$case_dir/state/task-x1.meta"
  run_validation_case "$case_dir" 126 --unvalidated
  expect_code 0 "$(cat "$case_dir/rc")" "direct-pr-attended: an explicit instruction must merge a direct-PR PR"
  assert_logged_gh_merge "$case_dir" 126 example/repo --squash
  pass "fm-pr-merge merges a direct-PR PR only on an explicit captain instruction"
}

test_task_without_a_mode_needs_the_validation_proof() {
  local case_dir head=8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b8b
  case_dir=$(make_case no-mode-no-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  grep -v '^mode=' "$case_dir/state/task-x1.meta" > "$case_dir/meta.new"
  mv "$case_dir/meta.new" "$case_dir/state/task-x1.meta"
  : > "$case_dir/nm-default-absent"
  run_validation_case "$case_dir" 127
  expect_code 1 "$(cat "$case_dir/rc")" "no-mode-no-run: a task with no recorded mode must still need a run"
  assert_grep 'no validation run is proven for its head' "$case_dir/stderr" \
    "no-mode-no-run: the refusal did not name the missing run"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "no-mode-no-run: gh pr merge ran without a run"

  # A mode firstmate does not know is no licence to skip the proof either.
  case_dir=$(make_case unknown-mode-no-run)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  sed 's/^mode=no-mistakes$/mode=ship/' "$case_dir/state/task-x1.meta" > "$case_dir/meta.new"
  mv "$case_dir/meta.new" "$case_dir/state/task-x1.meta"
  : > "$case_dir/nm-default-absent"
  run_validation_case "$case_dir" 127
  expect_code 1 "$(cat "$case_dir/rc")" "unknown-mode-no-run: an unknown mode must still need a run"
  assert_grep 'no validation run is proven for its head' "$case_dir/stderr" \
    "unknown-mode-no-run: the refusal did not name the missing run"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "unknown-mode-no-run: gh pr merge ran without a run"
  pass "fm-pr-merge holds a task with no recorded or an unknown mode to the validation proof"
}

test_gitlab_merge_request_needs_the_validation_proof() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-no-run)
  : > "$case_dir/nm-default-absent"
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "gitlab-no-run: a GitLab MR with no run must be refused"
  assert_grep "no validation run is proven for its head $MR_HEAD" "$case_dir/stderr" \
    "gitlab-no-run: the refusal did not name the unproven head"
  [ -z "$(glab_merge_line "$case_dir/glab.log")" ] || fail "gitlab-no-run: glab merged without a run"

  case_dir=$(make_gitlab_case gitlab-validated)
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 0 "$rc" "gitlab-validated: a GitLab MR with a run at its head must merge"
  assert_grep "verified: no-mistakes run $NM_DEFAULT_RUN validated head $MR_HEAD of $MR_URL" \
    "$case_dir/stderr" "gitlab-validated: the proving run was not named"
  pass "fm-pr-merge holds GitLab merge requests to the same validation proof"
}

# --- Linear board, merge half ----------------------------------------------
#
# Done at merge: a card reaches the team's completed status once the merge is
# PROVEN, at the same point the merged branch is deleted. Each case names the
# mutant it kills.

# Red on: bin/fm-pr-merge.sh does not advance the board after a proven merge.
# It also pins the target: the team defines `Verified` as a second completed
# status, and moving a card there is the captain's own call, never firstmate's.
test_a_proven_merge_moves_its_card_to_the_teams_completed_status() {
  local case_dir rc out
  case_dir=$(make_case linear-merge-moves)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
  add_linear_mocks "$case_dir" BLU-3268

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "linear-merge-moves: the merge should succeed"
  out=$(cat "$case_dir/stdout" "$case_dir/stderr")
  assert_contains "$out" "BLU-3268 moved to Done" \
    "the merge did not report moving the card to the team's completed status"
  assert_equals "st-done " "$(linear_mutations "$case_dir")" \
    "the merge did not move the card to exactly the team's first completed status"
  pass "a proven merge moves its card to the team's completed status, never to Verified"
}

# Red on: bin/fm-pr-merge.sh sets the completed status unconditionally. A card
# the captain already closed by hand - or already marked Verified - must come out
# of a merge exactly as it went in.
test_a_merge_leaves_an_already_completed_card_alone() {
  local case_dir rc out current
  for current in "st-done Done completed" "st-verified Verified completed"; do
    case_dir=$(make_case "linear-merge-keeps-${current%% *}")
    mkdir -p "$case_dir/wt"
    add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
    add_linear_mocks "$case_dir" BLU-3268 "$current"

    set +e
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e

    expect_code 0 "$rc" "the merge should succeed with a card at $current"
    out=$(cat "$case_dir/stdout" "$case_dir/stderr")
    assert_contains "$out" "left in" "the merge did not report leaving the card alone: $out"
    assert_equals "" "$(linear_mutations "$case_dir")" \
      "a card already at $current was moved anyway"
  done
  pass "a merge leaves a card the captain already completed or verified exactly where it is"
}

# Red on: bin/fm-pr-merge.sh lets a board failure change the merge's outcome. The
# merge has already landed at this point and is durable whatever the board does,
# so the only correct behavior is to report it and exit 0 - the same rule the
# branch deletion above follows.
test_a_linear_failure_never_fails_a_landed_merge() {
  local case_dir rc out
  case_dir=$(make_case linear-merge-fails)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
  add_linear_mocks "$case_dir" BLU-3268
  : > "$case_dir/linear-fail"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "a board failure must not fail a landed merge"
  assert_grep 'pr=https://github.com/example/repo/pull/9' "$case_dir/state/task-x1.meta" \
    "the merge's own bookkeeping was lost"
  assert_grep 'actionable:' "$case_dir/stderr" \
    "the board failure was not reported where a reader will see it"
  assert_present "$case_dir/github-delete-branch-called" \
    "the branch cleanup that precedes the board move did not run"
  pass "a Linear failure never fails a landed merge and is reported, not swallowed"
}

# Red on: bin/fm-pr-merge.sh advances the board anywhere before the merge is
# proven. "Done at merge" means exactly that - a refused merge must leave the
# card where the dispatch put it, because the work has not landed.
test_a_refused_merge_leaves_the_card_alone() {
  local case_dir head=9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b9b
  case_dir=$(make_case linear-merge-refused)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  add_linear_mocks "$case_dir" BLU-3268
  # No validation run anywhere, so the merge is refused before the forge call.
  printf 'done: PR https://github.com/example/repo/pull/121 checks green\n' \
    > "$case_dir/state/task-x1.status"
  run_validation_case "$case_dir" 121

  expect_code 1 "$(cat "$case_dir/rc")" "a merge with no validation proof must be refused"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "the refused case still merged"
  assert_equals "" "$(linear_mutations "$case_dir")" \
    "a refused merge moved the card anyway"
  pass "a refused merge leaves its card exactly where the dispatch put it"
}

# Red on: bin/fm-pr-merge.sh moves every card a grouped job delivers at each of
# its merges (today's behaviour, and the mutant that drops the title scoping in
# bin/fm-linear-lib.sh). A job planned as three pull requests ships only what
# this one's title names, so the unit's card and three members stay put.
test_one_of_several_pull_requests_moves_only_the_cards_its_title_names() {
  local case_dir rc out
  case_dir=$(make_case linear-merge-scoped)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
  add_linear_mocks "$case_dir" BLU-4330
  add_linear_group "$case_dir" 3 "feat(app): first slice (BLU-4332, BLU-4334)" \
    m-one:BLU-4331 m-two:BLU-4332 m-three:BLU-4333 m-four:BLU-4334 m-five:BLU-4335

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "linear-merge-scoped: the merge should succeed"
  out=$(cat "$case_dir/stdout" "$case_dir/stderr")
  assert_equals "BLU-4332 BLU-4334 " "$(linear_moved_cards "$case_dir")" \
    "the merge did not move exactly the two cards its title names: $out"
  assert_contains "$out" "BLU-4330, BLU-4331, BLU-4333, BLU-4335 left unmoved" \
    "the merge did not name the cards it left unmoved: $out"
  pass "one of several planned pull requests moves only the cards its title names"
}

# Red on: a scoping that applies at any plan (for example a `-ge 1` test in
# bin/fm-linear-lib.sh), or that runs when no plan is recorded. A job planned as
# one pull request - or with no plan at all - ships everything at its merge, so
# every delivered card moves whatever the title says.
test_a_single_pull_request_job_moves_every_card_it_delivers() {
  local case_dir rc out plan
  for plan in 1 -; do
    case_dir=$(make_case "linear-merge-plan-${plan/-/none}")
    mkdir -p "$case_dir/wt"
    add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
    add_linear_mocks "$case_dir" BLU-4330
    add_linear_group "$case_dir" "$plan" "feat(app): the whole job (BLU-4331)" \
      m-one:BLU-4331 m-two:BLU-4332

    set +e
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e

    expect_code 0 "$rc" "the merge should succeed with pr_plan $plan"
    out=$(cat "$case_dir/stdout" "$case_dir/stderr")
    assert_equals "BLU-4330 BLU-4331 BLU-4332 " "$(linear_moved_cards "$case_dir")" \
      "a job with pr_plan $plan did not move every card it delivers: $out"
    assert_not_contains "$out" "left unmoved" "a job with pr_plan $plan left a card unmoved"
  done
  pass "a job planned as one pull request, or with no plan, moves every card it delivers"
}

# Red on: today's code (which moves BLU-4336 at this merge) and on a substring
# match of the card in the title. A title naming BLU-43361 does not name
# BLU-4336, so that card stays put while BLU-43361 moves.
test_a_longer_identifier_in_the_title_does_not_name_a_shorter_card() {
  local case_dir rc out
  case_dir=$(make_case linear-merge-whole-identifier)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
  add_linear_mocks "$case_dir" BLU-4336
  add_linear_group "$case_dir" 2 "fix(app): second slice [BLU-43361]" m-one:BLU-43361

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "linear-merge-whole-identifier: the merge should succeed"
  out=$(cat "$case_dir/stdout" "$case_dir/stderr")
  assert_equals "BLU-43361 " "$(linear_moved_cards "$case_dir")" \
    "a title naming BLU-43361 moved BLU-4336 too, or missed BLU-43361: $out"
  assert_contains "$out" "BLU-4336 left unmoved" \
    "the merge did not name BLU-4336 as left unmoved: $out"
  pass "a longer identifier in the title never names a shorter card"
}

# --- GitHub issue mirror, merge half ---------------------------------------
#
# A published item's issue is closed by firstmate at a PROVEN merge, since the
# pull request only refers to it. The mirror is reached only through
# bin/fm-github-issue-lib.sh's FM_GITHUB_ISSUE_CMD seam; the fake logs each call
# and fails on demand.

# add_issue_mocks <case_dir> <owner/repo#N>
add_issue_mocks() {
  local case_dir=$1 ref=$2
  fm_tasks_axi_in_case "$case_dir" add task-x1 "Item task-x1" --kind ship --repo app-web \
    || fail "fixture: could not add the backlog item"
  fm_tasks_axi_in_case "$case_dir" issue task-x1 "$ref" \
    || fail "fixture: could not record the GitHub issue"
  : > "$case_dir/issue-calls"
  cat > "$case_dir/fakebin/fm-fake-gh-issue" <<'SH'
#!/usr/bin/env bash
dir=$FM_FAKE_GH_DIR
printf '%s\n' "$*" >> "$dir/issue-calls"
if [ -e "$dir/issue-fail" ]; then
  echo 'gh: Server Error (HTTP 500)' >&2
  exit 1
fi
printf '{}\n'
SH
  chmod +x "$case_dir/fakebin/fm-fake-gh-issue"
}

# Red on: bin/fm-pr-merge.sh does not close a published item's issue after a
# proven merge, which would leave the only closer missing because the pull
# request carries no closing keyword.
test_a_proven_merge_closes_the_items_github_issue() {
  local case_dir rc
  case_dir=$(make_case issue-merge-closes)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
  add_issue_mocks "$case_dir" marano/firstmate#12

  set +e
  FM_FAKE_GH_DIR="$case_dir" FM_GITHUB_ISSUE_CMD="$case_dir/fakebin/fm-fake-gh-issue" \
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "issue-merge-closes: the merge should succeed"
  assert_contains "$(cat "$case_dir/stdout")" "marano/firstmate#12 closed" \
    "the merge did not report closing the issue"
  assert_grep 'api -X PATCH repos/marano/firstmate/issues/12 -f state=closed -f state_reason=completed' \
    "$case_dir/issue-calls" "the merge did not close the issue as completed"
  pass "a proven merge closes its item's GitHub issue"
}

# Red on: bin/fm-pr-merge.sh lets a mirror failure change a landed merge's
# outcome.
test_a_github_issue_failure_never_fails_a_landed_merge() {
  local case_dir rc
  case_dir=$(make_case issue-merge-fails)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
  add_issue_mocks "$case_dir" marano/firstmate#12
  : > "$case_dir/issue-fail"

  set +e
  FM_FAKE_GH_DIR="$case_dir" FM_GITHUB_ISSUE_CMD="$case_dir/fakebin/fm-fake-gh-issue" \
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "a mirror failure must not fail a landed merge"
  assert_grep 'pr=https://github.com/example/repo/pull/9' "$case_dir/state/task-x1.meta" \
    "the merge's own bookkeeping was lost"
  assert_grep 'actionable: the GitHub issue marano/firstmate#12 recorded on task-x1 could not be closed' \
    "$case_dir/stderr" "the mirror failure was not reported where a reader will see it"
  pass "a GitHub issue failure never fails a landed merge and is reported, not swallowed"
}

test_github_zero_exit_queue_required_refuses_with_exact_retry
test_github_closed_unqueued_outcome_omits_retry_flags
test_github_agreeing_queue_rules_keep_retry_guidance
test_github_conflicting_queue_rules_report_ambiguity
test_verified_merge_records_pr_and_head
test_pr_metadata_is_recorded_before_the_forge_call
test_merge_failure_propagates_after_recording
test_github_open_unqueued_outcome_refuses
test_github_unreadable_outcome_keeps_pr_bookkeeping
test_github_refusal_quotes_the_forge_output
test_github_unreadable_outcome_refusal_quotes_the_forge_output
test_github_accepted_queue_flags_do_not_echo_back_the_same_command
test_github_mismatched_queue_flags_still_name_the_retry
test_github_unrecognised_queue_method_still_names_the_queue
test_github_unreadable_queue_rules_are_not_reported_as_no_queue
test_github_plan_gated_403_reads_as_no_queue
test_github_no_queue_rule_says_nothing_about_a_queue
test_github_unmerged_fallback_cannot_replace_queue_aware_read
test_github_auto_merge_without_queue_refuses_legibly
test_github_failed_merge_never_claims_armed_auto_merge
test_github_failed_merge_with_queue_flags_never_claims_acceptance
test_github_failed_gh_read_falls_back_to_gh_axi
test_github_failed_merge_names_an_observed_landed_state
test_github_without_gh_still_uses_gh_axi_merge
test_github_without_gh_failed_read_keeps_bookkeeping
test_github_merged_outcome_is_verified
test_github_confirmed_merge_arms_the_base_branch_ci_watch
test_github_verified_merge_requires_poll_recording
test_github_queued_outcome_is_verified
test_github_queue_required_refusal_names_retry_flags
test_extra_merge_args_forwarded
test_missing_meta_refuses_before_merge
test_malformed_url_refuses_before_merge
test_rejects_unsafe_url_segments_before_recording
test_repo_override_args_refuse_before_recording
test_bundled_repo_override_args_refuse_before_recording
test_explicit_merge_method_not_overridden
test_method_equals_merge_method_not_overridden
test_parses_pr_url_for_gh_axi
test_github_still_forwards_sha_arg
test_gitlab_url_resolves_and_merges
test_gitlab_host_comes_from_the_url
test_gitlab_imposes_no_merge_method
test_gitlab_extra_args_forwarded
test_gitlab_merge_failure_propagates
test_gitlab_each_condition_refuses_independently
test_gitlab_reports_every_failing_condition
test_gitlab_stale_recorded_head_is_reported
test_gitlab_unreadable_state_refuses
test_gitlab_invalid_head_refuses
test_gitlab_missing_tool_refuses_before_recording

# The merge gate asks whether the task is still held for the captain. A home
# that carries no backlog records no captain calls at all, so nothing can be
# held and the merge must proceed; a backlog that EXISTS but cannot be read may
# hide a live hold, so that one must refuse. The two states are distinct and
# only the second is a refusal.
test_absent_backlog_still_merges() {
  local case_dir rc
  case_dir=$(make_case absent-backlog-merges)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 6161616161616161616161616161616161616161
  : > "$case_dir/gh-axi.log"
  rm -f "$case_dir/home/data/backlog.md"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/61 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "absent-backlog-merges: a home with no backlog must still merge"
  assert_no_grep 'held for the captain' "$case_dir/stderr" \
    "absent-backlog-merges: an absent backlog was read as a captain hold"
  assert_logged_gh_merge "$case_dir" 61 example/repo --squash
  pass "fm-pr-merge proceeds when the home carries no backlog at all"
}

test_external_hold_refuses_the_merge_until_unhold() {
  local case_dir rc
  case_dir=$(make_case external-hold-refuses)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 6363636363636363636363636363636363636363
  : > "$case_dir/gh-axi.log"
  fm_tasks_axi_in_case "$case_dir" add task-x1 'Held delivery' --kind ship
  fm_tasks_axi_in_case "$case_dir" hold task-x1 --kind external \
    --reason 'the described change has not shipped'

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/63 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "external-hold-refuses: an externally held task must not merge"
  assert_grep 'held on an outside party: the described change has not shipped' "$case_dir/stderr" \
    "external-hold-refuses: the refusal did not name the hold reason"
  assert_grep 'bin/fm-tasks-axi.sh unhold task-x1' "$case_dir/stderr" \
    "external-hold-refuses: the refusal did not name the release command"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "external-hold-refuses: gh pr merge ran on a held task"

  fm_tasks_axi_in_case "$case_dir" unhold task-x1
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/63 \
    > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "external-hold-refuses: unhold should permit the merge"$'\n'"$(cat "$case_dir/stderr")"
  assert_logged_gh_merge "$case_dir" 63 example/repo --squash
  pass "fm-pr-merge refuses an externally held task until unhold"
}

test_external_hold_on_a_delivered_member_refuses_the_merge_until_unhold() {
  local case_dir rc
  case_dir=$(make_case external-hold-member)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 6464646464646464646464646464646464646464
  : > "$case_dir/gh-axi.log"
  printf 'delivers=member-a\n' >> "$case_dir/state/task-x1.meta"
  fm_tasks_axi_in_case "$case_dir" add task-x1 'Unit delivery' --kind ship
  fm_tasks_axi_in_case "$case_dir" add member-a 'Held member' --kind ship
  fm_tasks_axi_in_case "$case_dir" hold member-a --kind external \
    --reason 'the described change has not shipped'

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/64 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "external-hold-member: a unit with a held member must not merge"
  assert_grep 'task member-a is held on an outside party: the described change has not shipped' \
    "$case_dir/stderr" "external-hold-member: the refusal did not name the held member"
  assert_grep 'bin/fm-tasks-axi.sh unhold member-a' "$case_dir/stderr" \
    "external-hold-member: the refusal did not name the release command"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "external-hold-member: gh pr merge ran with a held member"

  fm_tasks_axi_in_case "$case_dir" unhold member-a
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/64 \
    > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "external-hold-member: unhold should permit the merge"$'\n'"$(cat "$case_dir/stderr")"
  assert_logged_gh_merge "$case_dir" 64 example/repo --squash
  pass "fm-pr-merge refuses a unit with an externally held member until unhold"
}

test_unreadable_backlog_refuses_the_merge() {
  local case_dir rc
  case_dir=$(make_case unreadable-backlog-refuses)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 6262626262626262626262626262626262626262
  : > "$case_dir/gh-axi.log"
  chmod 000 "$case_dir/home/data/backlog.md"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/62 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  chmod 644 "$case_dir/home/data/backlog.md"

  expect_code 1 "$rc" "unreadable-backlog-refuses: an unreadable authority record must refuse"
  assert_grep 'refusing to merge' "$case_dir/stderr" \
    "unreadable-backlog-refuses: the refusal did not say it refused to merge"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "unreadable-backlog-refuses: the forge merge ran despite an unreadable record"
  pass "fm-pr-merge refuses when the backlog exists but cannot be read"
}

test_unreadable_backend_config_refuses_the_merge() {
  local case_dir rc
  case_dir=$(make_case unreadable-backend-config-refuses)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 6363636363636363636363636363636363636363
  : > "$case_dir/gh-axi.log"
  rm -f "$case_dir/home/data/backlog.md"
  chmod 000 "$case_dir/home/.tasks.toml"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/63 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  chmod 644 "$case_dir/home/.tasks.toml"

  expect_code 1 "$rc" "unreadable-backend-config-refuses: an unreadable authority route must refuse"
  assert_grep 'tasks-axi backend configuration cannot be read' "$case_dir/stderr" \
    "unreadable-backend-config-refuses: the unreadable authority route was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "unreadable-backend-config-refuses: the forge merge ran despite an unreadable authority route"
  pass "fm-pr-merge refuses when its configured backend cannot be read"
}

test_unreadable_user_backend_config_refuses_the_merge() {
  local case_dir rc user_config
  case_dir=$(make_case unreadable-user-backend-config-refuses)
  user_config="$case_dir/user-home/.tasks-axi/config.toml"
  mkdir -p "$case_dir/wt" "${user_config%/*}"
  add_gh_mocks "$case_dir" 6464646464646464646464646464646464646464
  : > "$case_dir/gh-axi.log"
  rm -f "$case_dir/home/.tasks.toml" "$case_dir/home/data/backlog.md"
  printf '%s\n' 'backend = "beads"' > "$user_config"
  chmod 000 "$user_config"

  set +e
  FM_TEST_USER_HOME="$case_dir/user-home" \
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/64 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  chmod 644 "$user_config"

  expect_code 1 "$rc" "unreadable-user-backend-config-refuses: an unreadable authority route must refuse"
  assert_grep "tasks-axi backend configuration cannot be read at $user_config" "$case_dir/stderr" \
    "unreadable-user-backend-config-refuses: the unreadable authority route was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "unreadable-user-backend-config-refuses: the forge merge ran despite an unreadable authority route"
  pass "fm-pr-merge refuses when its user backend configuration cannot be read"
}

test_untraversable_user_backend_config_directory_refuses_the_merge() {
  local case_dir rc user_config
  case_dir=$(make_case untraversable-user-backend-config-directory-refuses)
  user_config="$case_dir/user-home/.tasks-axi/config.toml"
  mkdir -p "$case_dir/wt" "${user_config%/*}"
  add_gh_mocks "$case_dir" 6666666666666666666666666666666666666666
  : > "$case_dir/gh-axi.log"
  rm -f "$case_dir/home/.tasks.toml" "$case_dir/home/data/backlog.md"
  printf '%s\n' 'backend = "beads"' > "$user_config"
  chmod 000 "${user_config%/*}"

  set +e
  FM_TEST_USER_HOME="$case_dir/user-home" \
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/66 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  chmod 755 "${user_config%/*}"

  expect_code 1 "$rc" "untraversable-user-backend-config-directory-refuses: an unreadable authority route must refuse"
  assert_grep "tasks-axi backend configuration cannot be read at $user_config" "$case_dir/stderr" \
    "untraversable-user-backend-config-directory-refuses: the unreadable authority route was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "untraversable-user-backend-config-directory-refuses: the forge merge ran despite an unreadable authority route"
  pass "fm-pr-merge refuses when its user backend configuration directory cannot be traversed"
}

test_absent_user_backend_config_directory_and_backlog_still_merge() {
  local case_dir rc
  case_dir=$(make_case absent-user-backend-config-directory-and-backlog-merges)
  mkdir -p "$case_dir/wt" "$case_dir/user-home"
  add_gh_mocks "$case_dir" 6767676767676767676767676767676767676767
  : > "$case_dir/gh-axi.log"
  rm -f "$case_dir/home/.tasks.toml" "$case_dir/home/data/backlog.md"

  set +e
  FM_TEST_USER_HOME="$case_dir/user-home" \
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/67 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "absent-user-backend-config-directory-and-backlog-merges: sound defaults and no backlog must permit merging"
  [ "$(grep -c '^pr merge ' "$case_dir/gh.log")" -eq 1 ] \
    || fail "absent-user-backend-config-directory-and-backlog-merges: the forge must merge exactly once"
  assert_logged_gh_merge "$case_dir" 67 example/repo --squash
  pass "fm-pr-merge proceeds once when its user configuration directory and backlog are genuinely absent"
}

test_backend_override_bypasses_unreadable_user_config() {
  local case_dir rc user_config
  case_dir=$(make_case backend-override-bypasses-unreadable-user-config)
  user_config="$case_dir/user-home/.tasks-axi/config.toml"
  mkdir -p "$case_dir/wt" "${user_config%/*}"
  add_gh_mocks "$case_dir" 6565656565656565656565656565656565656565
  : > "$case_dir/gh-axi.log"
  rm -f "$case_dir/home/.tasks.toml" "$case_dir/home/data/backlog.md"
  printf '%s\n' 'backend = "beads"' > "$user_config"
  chmod 000 "$user_config"

  set +e
  TASKS_AXI_BACKEND=markdown FM_TEST_USER_HOME="$case_dir/user-home" \
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/65 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  chmod 644 "$user_config"

  expect_code 0 "$rc" "backend-override-bypasses-unreadable-user-config: an explicit backend must bypass config"
  assert_logged_gh_merge "$case_dir" 65 example/repo --squash
  pass "fm-pr-merge honors a backend override over an unreadable user configuration"
}

test_github_red_checks_refuse_and_allow_red_waives_named() {
  local case_dir rc head
  head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  case_dir=$(make_case github-red-checks)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/80 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-red: a red check must refuse"
  assert_grep "check 'lint' is not green" "$case_dir/stderr" \
    "github-red: the red check was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-red: gh pr merge ran on a red PR"

  case_dir=$(make_case github-allow-red)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/81 \
    --allow-red lint \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "github-allow-red: named waiver should merge"
  assert_logged_gh_merge "$case_dir" 81 example/repo --squash
  pass "fm-pr-merge refuses red GitHub checks and waives only a named --allow-red check"
}

# A draft cannot be merged, and neither can a pull request whose draft state the
# forge did not report as a boolean; both refuse before any merge call. The
# merge records through fm-pr-check.sh, whose arm-time draft refusal must stand
# aside so this merge-time refusal is the one reported and pr= is still recorded.
test_github_draft_or_unreadable_draft_state_refuses() {
  local case_dir rc head label filter
  head=dddddddddddddddddddddddddddddddddddddddd
  for label in draft unreadable; do
    case_dir=$(make_case "github-$label")
    mkdir -p "$case_dir/wt"
    add_gh_mocks "$case_dir" "$head"
    case "$label" in
      draft) filter='.isDraft = true' ;;
      *) filter='del(.isDraft)' ;;
    esac
    jq -c "$filter" "$case_dir/github-view.json" > "$case_dir/github-view.tmp"
    mv "$case_dir/github-view.tmp" "$case_dir/github-view.json"

    set +e
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e
    expect_code 1 "$rc" "github-$label: a pull request not read as non-draft must refuse"
    assert_grep "the pull request is a draft" "$case_dir/stderr" \
      "github-$label: the draft state was not named"
    assert_no_grep 'pr merge' "$case_dir/gh.log" \
      "github-$label: gh pr merge ran without a non-draft reading"
    assert_no_grep 'mark it ready for review' "$case_dir/stderr" \
      "github-$label: the arm-time draft refusal preempted the merge refusal"
    grep -qxF 'pr=https://github.com/example/repo/pull/82' "$case_dir/state/task-x1.meta" \
      || fail "github-$label: pr= was not recorded before the merge refusal"
  done
  pass "fm-pr-merge refuses a draft pull request and one with no boolean draft state"
}

# When the base branch advances, GitHub cancels a pull request's in-flight run
# and re-triggers it, leaving the cancelled run in the rollup beside the passing
# re-run while reporting the pull request itself CLEAN. The merge must follow the
# current run rather than the one that re-run replaced.
test_superseded_failed_check_run_no_longer_refuses() {
  local case_dir head
  head=cccccccccccccccccccccccccccccccccccccccc
  case_dir=$(make_case github-superseded-red)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run ci COMPLETED CANCELLED 2026-01-01T00:00:01Z)" \
    "$(check_run ci COMPLETED SUCCESS 2026-01-01T00:00:09Z)"

  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/90 \
    > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "github-superseded-red: a failed run replaced by a passing re-run must merge"$'\n'"$(cat "$case_dir/stderr")"
  assert_logged_gh_merge "$case_dir" 90 example/repo --squash
  pass "fm-pr-merge merges when a failed check run was replaced by a passing re-run"
}

# Legacy status contexts remain independent from check runs, even when their
# reported names match.
test_check_runs_never_supersede_status_contexts() {
  local case_dir rc head
  head=cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd
  case_dir=$(make_case github-cross-check-kind)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(status_context ci FAILURE)" \
    "$(check_run ci COMPLETED SUCCESS 2026-01-01T00:00:09Z)"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/97 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-cross-check-kind: a failing status context must refuse"
  assert_grep "check 'ci' is not green" "$case_dir/stderr" \
    "github-cross-check-kind: the status context was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-cross-check-kind: a passing check run hid a failing status context"
  pass "fm-pr-merge never lets a check run supersede a legacy status context"
}

# The inverse, and the one that matters most: a check whose current run failed is
# still red however many earlier runs of it passed.
test_current_failed_check_run_still_refuses() {
  local case_dir rc head
  head=dddddddddddddddddddddddddddddddddddddddd
  case_dir=$(make_case github-current-red)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run ci COMPLETED SUCCESS 2026-01-01T00:00:01Z)" \
    "$(check_run ci COMPLETED FAILURE 2026-01-01T00:00:09Z)"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/91 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-current-red: a currently failing check must refuse"
  assert_grep "check 'ci' is not green" "$case_dir/stderr" \
    "github-current-red: the red check was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-current-red: gh pr merge ran on a currently failing check"
  pass "fm-pr-merge still refuses when a check's current run failed after an earlier pass"
}

# Run generation follows startedAt rather than the order overlapping runs finish.
test_late_finishing_old_success_does_not_hide_current_failure() {
  local case_dir rc head
  head=dededededededededededededededededededede
  case_dir=$(make_case github-old-success-finishes-last)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run ci COMPLETED SUCCESS 2026-01-01T00:00:01Z 2026-01-01T00:00:10Z)" \
    "$(check_run ci COMPLETED FAILURE 2026-01-01T00:00:09Z 2026-01-01T00:00:09Z)"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/98 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-old-success-finishes-last: the later-started failure must refuse"
  assert_grep "check 'ci' is not green" "$case_dir/stderr" \
    "github-old-success-finishes-last: the current failure was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-old-success-finishes-last: completion order hid the current failure"
  pass "fm-pr-merge uses start order when the old success finishes last"
}

# A cancelled old run may settle after the passing re-run that superseded it.
test_late_finishing_old_cancellation_is_superseded() {
  local case_dir head
  head=dfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdf
  case_dir=$(make_case github-old-cancellation-finishes-last)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run ci COMPLETED CANCELLED 2026-01-01T00:00:01Z 2026-01-01T00:00:10Z)" \
    "$(check_run ci COMPLETED SUCCESS 2026-01-01T00:00:09Z 2026-01-01T00:00:09Z)"

  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/99 \
    > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "github-old-cancellation-finishes-last: the passing re-run must merge"$'\n'"$(cat "$case_dir/stderr")"
  assert_logged_gh_merge "$case_dir" 99 example/repo --squash
  pass "fm-pr-merge supersedes an old cancellation that finishes last"
}

# A re-run that has not finished proves nothing, so it can neither be superseded
# nor supersede: the check stays red whether the run it replaces passed or failed.
test_unfinished_rerun_keeps_a_check_red() {
  local case_dir rc head prior
  head=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
  for prior in FAILURE SUCCESS; do
    case_dir=$(make_case "github-pending-rerun-$prior")
    mkdir -p "$case_dir/wt"
    add_gh_mocks "$case_dir" "$head"
    write_github_rollup_json "$case_dir" "$head" \
      "$(check_run ci COMPLETED "$prior" 2026-01-01T00:00:01Z)" \
      "$(check_run ci IN_PROGRESS - -)"

    set +e
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/92 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e
    expect_code 1 "$rc" "github-pending-rerun-$prior: an unfinished re-run must refuse"
    assert_grep "check 'ci' is not green" "$case_dir/stderr" \
      "github-pending-rerun-$prior: the pending check was not named"
    assert_no_grep 'pr merge' "$case_dir/gh.log" \
      "github-pending-rerun-$prior: gh pr merge ran with a re-run still in flight"
  done
  pass "fm-pr-merge keeps a check red while its re-run is still in flight"
}

# Supersession is scoped to one check name, which is also the name --allow-red
# matches, so a newer passing check never clears a different check's failure.
test_supersession_never_crosses_check_names() {
  local case_dir rc head
  head=ffffffffffffffffffffffffffffffffffffffff
  case_dir=$(make_case github-cross-name)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run lint COMPLETED FAILURE 2026-01-01T00:00:01Z)" \
    "$(check_run ci COMPLETED SUCCESS 2026-01-01T00:00:09Z)"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/93 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-cross-name: another check passing must not clear this failure"
  assert_grep "check 'lint' is not green" "$case_dir/stderr" \
    "github-cross-name: the red check was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-cross-name: gh pr merge ran on a red check of a different name"
  pass "fm-pr-merge never lets one check's pass clear another check's failure"
}

# Supersession has to be proven from the forge's own start timestamps, so a run
# GitHub dated in any other way is treated as undated and clears nothing.
test_undated_runs_never_supersede() {
  local case_dir rc spec label older newer
  local head=0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a
  set -- \
    'undated-failure|-|2026-01-01T00:00:09Z' \
    'undated-pass|2026-01-01T00:00:01Z|-' \
    'fractional-pass|2026-01-01T00:00:01Z|2026-01-01T00:00:09.500Z' \
    'offset-pass|2026-01-01T00:00:01Z|2026-01-01T00:00:09+00:00'
  for spec in "$@"; do
    label=${spec%%|*}
    older=${spec#*|}
    older=${older%%|*}
    newer=${spec##*|}
    case_dir=$(make_case "github-undated-$label")
    mkdir -p "$case_dir/wt"
    add_gh_mocks "$case_dir" "$head"
    write_github_rollup_json "$case_dir" "$head" \
      "$(check_run ci COMPLETED FAILURE "$older")" \
      "$(check_run ci COMPLETED SUCCESS "$newer")"

    set +e
    run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/94 \
      > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e
    expect_code 1 "$rc" "github-undated-$label: an unproven supersession must refuse"
    assert_grep "check 'ci' is not green" "$case_dir/stderr" \
      "github-undated-$label: the red check was not named"
    assert_no_grep 'pr merge' "$case_dir/gh.log" \
      "github-undated-$label: gh pr merge ran on an unproven supersession"
  done
  pass "fm-pr-merge clears a failure only on a proven later pass of the same check"
}

# A superseded failure changes nothing about the waiver: --allow-red still covers
# exactly the named check, still needs every other check green, and the merge is
# still bound to the verified head.
test_allow_red_still_waives_only_the_current_failure() {
  local case_dir rc head
  head=0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b
  case_dir=$(make_case github-superseded-allow-red-wrong-name)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run ci COMPLETED FAILURE 2026-01-01T00:00:01Z)" \
    "$(check_run ci COMPLETED SUCCESS 2026-01-01T00:00:09Z)" \
    "$(check_run lint COMPLETED FAILURE 2026-01-01T00:00:09Z)"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/95 \
    --allow-red ci > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "superseded-allow-red-wrong-name: waiving the green check must not merge"
  assert_grep "check 'lint' is not green" "$case_dir/stderr" \
    "superseded-allow-red-wrong-name: the unwaived red check was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "superseded-allow-red-wrong-name: gh pr merge ran with an unwaived red check"

  case_dir=$(make_case github-superseded-allow-red-named)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run ci COMPLETED FAILURE 2026-01-01T00:00:01Z)" \
    "$(check_run ci COMPLETED SUCCESS 2026-01-01T00:00:09Z)" \
    "$(check_run lint COMPLETED FAILURE 2026-01-01T00:00:09Z)"
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/96 \
    --allow-red lint > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "superseded-allow-red-named: the named waiver should merge"$'\n'"$(cat "$case_dir/stderr")"
  assert_logged_gh_merge "$case_dir" 96 example/repo --squash
  pass "fm-pr-merge keeps --allow-red scoped to its named check beside a superseded failure"
}

test_allow_red_is_refused_while_away() {
  local case_dir rc head
  head=abababababababababababababababababababab
  case_dir=$(make_case github-allow-red-away)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint
  write_away_record "$case_dir" --grant task-x1
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
    --allow-red lint \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "github-allow-red-away: --allow-red must be refused while away"
  assert_grep '--allow-red is attended-only' "$case_dir/stderr" \
    "github-allow-red-away: refusal did not name attended-only"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-allow-red-away: gh pr merge ran despite away --allow-red"

  case_dir=$(make_case github-allow-red-away-after-view)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint
  write_away_record "$case_dir" --grant task-x1
  mv "$case_dir/state/.afk-contract" "$case_dir/away-record-after-view"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
    --allow-red lint \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "github-allow-red-away-after-view: late away publication must refuse --allow-red"
  assert_grep '--allow-red is attended-only' "$case_dir/stderr" \
    "github-allow-red-away-after-view: late refusal did not name attended-only"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-allow-red-away-after-view: gh pr merge ran after late away publication"
  pass "fm-pr-merge rechecks away presence before an attended red merge"
}

test_allow_red_requires_one_separate_name() {
  local case_dir rc head
  head=afafafafafafafafafafafafafafafafafafafaf

  case_dir=$(make_case github-allow-red-equals)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/87 \
    --allow-red=lint > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "github-allow-red-equals: equals form must be refused"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-allow-red-equals: gh pr merge ran for the equals alias"

  case_dir=$(make_case github-allow-red-duplicate)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/88 \
    --allow-red lint --allow-red unit > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "github-allow-red-duplicate: duplicate waiver must be refused"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "github-allow-red-duplicate: gh pr merge ran for duplicate waivers"
  pass "fm-pr-merge accepts exactly one separately named red-check waiver"
}

test_away_grant_and_yolo_and_hold_for_return() {
  local case_dir rc url head
  head=acacacacacacacacacacacacacacacacacacacac
  url=https://github.com/example/repo/pull/83

  case_dir=$(make_case away-held)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_away_record "$case_dir"
  set +e
  run_pr_merge "$case_dir" task-x1 "$url" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "away-held: ungranted merge must refuse"
  assert_grep 'task task-x1 is held for the captain return' "$case_dir/stderr" \
    "away-held: refusal did not name hold-for-return"
  assert_grep 'held because: no standing merge authority on this project; nobody has ruled' "$case_dir/stderr" \
    "away-held: refusal did not name why the task carries no merge authority"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "away-held: gh pr merge ran without a grant"

  case_dir=$(make_case away-held-attended-override)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_away_record "$case_dir"
  set +e
  run_pr_merge "$case_dir" task-x1 "$url" --attended-override \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "away-held-override: --attended-override must not skip the grant"
  assert_grep 'task task-x1 is held for the captain return' "$case_dir/stderr" \
    "away-held-override: override skipped the grant"

  case_dir=$(make_case away-grant)
  mkdir -p "$case_dir/wt" "$case_dir/home"
  add_gh_mocks "$case_dir" "$head"
  write_away_record "$case_dir" --grant task-x1
  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "away-grant: granted green merge should succeed"
  assert_logged_gh_merge "$case_dir" 83 example/repo --squash
  assert_grep "merge landed: task-x1 $url away-grant" "$case_dir/state/.wake-queue" \
    "away-grant: the durable outcome did not tag away-grant"

  case_dir=$(make_case away-yolo)
  mkdir -p "$case_dir/wt" "$case_dir/home"
  add_gh_mocks "$case_dir" "$head"
  printf '\nyolo=on\n' >> "$case_dir/state/task-x1.meta"
  write_away_record "$case_dir"
  FM_TEST_HOME="$case_dir/home" run_pr_merge "$case_dir" task-x1 "$url" \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "away-yolo: yolo green merge should succeed"
  assert_grep "merge landed: task-x1 $url yolo" "$case_dir/state/.wake-queue" \
    "away-yolo: the durable outcome did not tag yolo"
  pass "away merges require yolo or a grant, and --attended-override does not skip that"
}

test_away_posture_refuses_asynchronous_merge_paths() {
  local case_dir rc url head merge_line
  head=abababababababababababababababababababab
  url=https://github.com/example/repo/pull/89

  case_dir=$(make_case away-auto-refused)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_away_record "$case_dir" --grant task-x1
  set +e
  run_pr_merge "$case_dir" task-x1 "$url" --attended-override -- --auto --merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "away-auto-refused: auto-merge must be attended-only"
  assert_grep '--auto is attended-only' "$case_dir/stderr" \
    "away-auto-refused: refusal did not name the asynchronous flag"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "away-auto-refused: gh pr merge ran for an away auto-merge request"

  case_dir=$(make_case away-queue-refused)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf 'merge_method=MERGE\n' > "$case_dir/github-rules"
  write_away_record "$case_dir" --grant task-x1
  set +e
  run_pr_merge "$case_dir" task-x1 "$url" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "away-queue-refused: a required merge queue must refuse before submission"
  assert_grep 'merge-queue state does not prove an immediate merge' "$case_dir/stderr" \
    "away-queue-refused: refusal did not explain the away restriction"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "away-queue-refused: gh received a merge that could enter its queue"

  case_dir=$(make_gitlab_case away-gitlab-auto)
  write_away_record "$case_dir" --grant task-x1
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" --attended-override -- --auto-merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "away-gitlab-auto: GitLab auto-merge must refuse"
  assert_grep 'GitLab auto-merge is attended-only' "$case_dir/stderr" \
    "away-gitlab-auto: refusal did not name auto-merge"
  [ -z "$(glab_merge_line "$case_dir/glab.log")" ] \
    || fail "away-gitlab-auto: glab received an asynchronous merge"

  case_dir=$(make_gitlab_case away-gitlab-configured merge_when_pipeline_succeeds=true)
  write_away_record "$case_dir" --grant task-x1
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "away-gitlab-configured: configured auto-merge must refuse"
  [ -z "$(glab_merge_line "$case_dir/glab.log")" ] \
    || fail "away-gitlab-configured: glab received a configured asynchronous merge"

  case_dir=$(make_gitlab_case away-gitlab-sync)
  write_away_record "$case_dir" --grant task-x1
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "away-gitlab-sync: an immediate granted merge should succeed"
  merge_line=$(glab_merge_line "$case_dir/glab.log")
  case "$merge_line" in
    *" --auto-merge=false") ;;
    *) fail "away-gitlab-sync: the final glab flag did not force an immediate merge: '$merge_line'" ;;
  esac
  pass "away posture permits immediate merges but refuses every asynchronous path"
}

test_away_grant_does_not_bypass_red_or_identity() {
  local case_dir rc head
  head=adadadadadadadadadadadadadadadadadadadad
  case_dir=$(make_case away-grant-red)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint
  write_away_record "$case_dir" --grant task-x1
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/84 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "away-grant-red: a grant must not waive red checks"
  assert_grep "check 'lint' is not green" "$case_dir/stderr" \
    "away-grant-red: C1 did not refuse the red check"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "away-grant-red: gh pr merge ran on a granted red PR"

  case_dir=$(make_case pr-identity-mismatch)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf '\npr=https://github.com/example/repo/pull/99\n' >> "$case_dir/state/task-x1.meta"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/85 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "pr-identity: a different recorded URL must refuse"
  assert_grep 'is bound to https://github.com/example/repo/pull/99' "$case_dir/stderr" \
    "pr-identity: refusal did not name the recorded URL"
  pass "a grant does not bypass red checks, and a recorded pr= must match the URL"
}

test_unreadable_away_record_refuses_merge() {
  local case_dir rc
  case_dir=$(make_case away-unreadable)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" aeaeaeaeaeaeaeaeaeaeaeaeaeaeaeaeaeaeaeae
  printf 'not-a-contract\n' > "$case_dir/state/.afk-contract"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/86 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "away-unreadable: an unreadable away record must refuse"
  assert_grep 'away-posture record could not be read' "$case_dir/stderr" \
    "away-unreadable: refusal did not fail closed"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "away-unreadable: gh pr merge ran despite an unreadable record"
  pass "an unreadable away-posture record refuses the merge instead of skipping the grant"
}

# The race this closes: the away record is read for merge authority and the
# forge is called afterwards, so an archive (the captain's return) or a grant
# revocation landing in between would merge on authority that no longer holds.
# away_change_script writes the change the gh mock attempts from inside the
# forge call, which IS that window. Its body drives the real away-record
# commands /afk and the return use, never a file edit, and takes a one-second
# lock bound so a contended case refuses quickly instead of waiting.
away_change_script() {  # <case-dir> <name>; script body on stdin
  local case_dir=$1 name=$2 path
  path="$case_dir/$name"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'set -eu\n'
    printf 'export FM_TEST_AFK_CONTRACT_LOCK_TIMEOUT=1\n'
    printf 'CONTRACT="%s/bin/fm-afk-contract.sh"\n' "$ROOT"
    cat
  } > "$path"
  chmod +x "$path"
  printf '%s\n' "$path"
}

# Two away-record changes, each attempted from inside the merge's critical
# section: the archive a captain return performs, and the replacement that
# revokes a grant. Neither may land there, and the merge must still complete on
# the authority it read.
test_away_record_cannot_change_between_the_authority_read_and_the_merge() {
  local case_dir rc mutate
  case_dir=$(make_case away-archive-at-merge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b
  write_away_record "$case_dir" --grant task-x1
  mutate=$(away_change_script "$case_dir" archive-at-merge <<'SH'
"$CONTRACT" archive
SH
  )

  export FM_TEST_AWAY_MUTATE_AT_MERGE="$mutate"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/71 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  unset FM_TEST_AWAY_MUTATE_AT_MERGE

  expect_code 0 "$rc" "away-archive-at-merge: the granted green merge should still land"
  [ -s "$case_dir/away-mutate-rc" ] \
    || fail "away-archive-at-merge: the archive was never attempted inside the merge"
  [ "$(cat "$case_dir/away-mutate-rc")" != 0 ] \
    || fail "away-archive-at-merge: the archive landed inside the merge's critical section"
  assert_grep 'locked by live process' "$case_dir/away-mutate-output" \
    "away-archive-at-merge: the refused archive did not name the live holder"
  assert_equals task-x1 "$(cat "$case_dir/away-grants-at-merge" 2>/dev/null || true)" \
    "away-archive-at-merge: the grant this merge read was not still standing at the forge call"
  assert_grep "merge landed: task-x1 https://github.com/example/repo/pull/71 away-grant" \
    "$case_dir/state/.wake-queue" \
    "away-archive-at-merge: the landed merge was not recorded under the grant it read"
  # The lock goes with the merge rather than leaking: the captain's return
  # archives the record on its first try once the merge is done.
  FM_HOME="$case_dir/home" FM_STATE_OVERRIDE="$case_dir/state" \
    "$ROOT/bin/fm-afk-contract.sh" archive >/dev/null \
    || fail "away-archive-at-merge: the record stayed locked after the merge"

  case_dir=$(make_case away-revoke-at-merge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c
  write_away_record "$case_dir" --grant task-x1
  mutate=$(away_change_script "$case_dir" revoke-at-merge <<'SH'
"$CONTRACT" propose --grant task-other
"$CONTRACT" confirm
SH
  )
  export FM_TEST_AWAY_MUTATE_AT_MERGE="$mutate"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/72 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  unset FM_TEST_AWAY_MUTATE_AT_MERGE

  expect_code 0 "$rc" "away-revoke-at-merge: the granted green merge should still land"
  [ "$(cat "$case_dir/away-mutate-rc" 2>/dev/null || true)" != 0 ] \
    || fail "away-revoke-at-merge: the replacement landed inside the critical section"
  assert_equals task-x1 "$(cat "$case_dir/away-grants-at-merge" 2>/dev/null || true)" \
    "away-revoke-at-merge: the grant was revoked inside the merge's critical section"
  pass "no away-record archive or grant revocation lands between the authority read and the merge"
}

# The same serialization from the other side. A revocation that wins the race
# lands BEFORE the in-lock authority read, and the merge then refuses: the lock
# decides an order, it never lets a stale grant through.
test_a_grant_revoked_before_the_merge_refuses_it() {
  local case_dir rc
  case_dir=$(make_case away-revoked-before-merge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d
  write_away_record "$case_dir"
  mv "$case_dir/state/.afk-contract" "$case_dir/away-record-after-view"
  write_away_record "$case_dir" --grant task-x1

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/73 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "away-revoked-before-merge: a revoked grant must refuse"
  assert_grep 'held for the captain return' "$case_dir/stderr" \
    "away-revoked-before-merge: refusal did not name hold-for-return"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "away-revoked-before-merge: gh pr merge ran on a revoked grant"
  pass "a grant revoked before the merge's own authority read refuses the merge"
}

# Fail closed. The lock is what makes the authority read and the merge one
# action, so a merge that cannot take it has no locked window to merge in and
# refuses - including on this attended case, where the record is absent and
# there is no grant to check at all.
test_merge_refuses_when_the_away_record_cannot_be_locked() {
  local case_dir rc holder_pid i lock
  case_dir=$(make_case away-lock-unavailable)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 4e4e4e4e4e4e4e4e4e4e4e4e4e4e4e4e4e4e4e4e
  lock="$case_dir/state/.afk-contract.lock"

  FM_STATE_OVERRIDE="$case_dir/state" bash -c '
    . "$1"
    fm_lock_acquire_wait "$2" || exit 10
    printf "ready\n" > "$3"
    while [ ! -e "$4" ]; do sleep 0.05; done
    fm_lock_release "$2"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$lock" "$case_dir/holder.ready" "$case_dir/release-holder" &
  holder_pid=$!
  i=0
  while [ "$i" -lt 100 ] && [ ! -s "$case_dir/holder.ready" ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -s "$case_dir/holder.ready" ] \
    || { kill "$holder_pid" 2>/dev/null || true; fail "away-lock-unavailable: the fixture never took the record lock"; }

  export FM_TEST_AFK_CONTRACT_LOCK_TIMEOUT=1
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/74 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  unset FM_TEST_AFK_CONTRACT_LOCK_TIMEOUT
  : > "$case_dir/release-holder"
  wait "$holder_pid" || fail "away-lock-unavailable: the fixture holder did not release cleanly"

  expect_code 1 "$rc" "away-lock-unavailable: an unlockable away record must refuse the merge"
  assert_grep 'could not be locked for the merge' "$case_dir/stderr" \
    "away-lock-unavailable: refusal did not name the lock it could not take"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "away-lock-unavailable: gh pr merge ran without the away-record lock"
  pass "a merge that cannot lock the away record refuses instead of merging unlocked"
}

test_allow_red_refused_on_gitlab() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-allow-red)
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" --allow-red lint \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "gitlab-allow-red: --allow-red must not apply on GitLab"
  assert_grep '--allow-red does not apply to GitLab' "$case_dir/stderr" \
    "gitlab-allow-red: refusal did not name GitLab"
  [ ! -s "$case_dir/glab.log" ] || fail "gitlab-allow-red: glab ran despite --allow-red"
  pass "fm-pr-merge refuses --allow-red on GitLab"
}

test_verified_merge_deletes_head_branch_after_proof() {
  local case_dir rc merge_line delete_line
  case_dir=$(make_case deletes-branch-after-proof)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" cafed00d000000000000000000000000cafed00d
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/80 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "deletes-branch-after-proof: fm-pr-merge should succeed"
  assert_grep "branch deleted: $GH_TEST_HEAD_BRANCH" "$case_dir/stdout" \
    "deletes-branch-after-proof: the head branch was not reported deleted"
  assert_grep "api -X DELETE repos/example/repo/git/refs/heads/$GH_TEST_HEAD_BRANCH" \
    "$case_dir/gh.log" \
    "deletes-branch-after-proof: the delete-ref API call was not made"
  merge_line=$(grep -n '^pr merge ' "$case_dir/gh.log" | head -1 | cut -d: -f1)
  delete_line=$(grep -n '/git/refs/heads/' "$case_dir/gh.log" | head -1 | cut -d: -f1)
  [ -n "$merge_line" ] && [ -n "$delete_line" ] && [ "$delete_line" -gt "$merge_line" ] \
    || fail "deletes-branch-after-proof: branch deletion did not happen strictly after the merge call"
  pass "fm-pr-merge deletes the head branch after a verified GitHub merge"
}

# Mutant proof: an unproved merge must leave the branch alone. Removing the
# ordering guard that keeps branch deletion strictly after proof of a landed
# merge turns this test red, because the failed-merge call site here is
# reached before that proof exists.
test_unproved_github_merge_leaves_branch_alone() {
  local case_dir rc
  case_dir=$(make_case unproved-merge-leaves-branch)
  mkdir -p "$case_dir/wt"
  add_gh_mocks_merge_fails "$case_dir" fadedfadedfadedfadedfadedfadedfadedfaded
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/81 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  [ "$rc" -ne 0 ] || fail "unproved-merge-leaves-branch: the failed merge should not report success"
  assert_no_grep '/git/refs/heads/' "$case_dir/gh.log" \
    "unproved-merge-leaves-branch: branch deletion ran before the merge was proven"
  pass "fm-pr-merge never deletes a branch behind an unproved merge"
}

# Mutant proof: a deletion failure must not turn a landed merge into a failed
# run. Making deletion failure fatal turns this test red.
test_branch_deletion_failure_does_not_fail_a_landed_merge() {
  local case_dir rc
  case_dir=$(make_case deletion-failure-does-not-fail-merge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 0ff1ce0000000000000000000000000000ff1ce0
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/github-delete-branch-fails"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "deletion-failure-does-not-fail-merge: a landed merge must still exit zero"
  assert_grep 'verified: https://github.com/example/repo/pull/82 is merged' "$case_dir/stdout" \
    "deletion-failure-does-not-fail-merge: the merge was not reported as landed"
  assert_grep "could not delete branch $GH_TEST_HEAD_BRANCH" "$case_dir/stderr" \
    "deletion-failure-does-not-fail-merge: the deletion failure was not reported"
  pass "fm-pr-merge reports a landed merge as done even when branch deletion fails"
}

# The branch-sweep record is fleet-wide rather than per task, so every case
# reads it from one place.
orphan_record_file() {  # <case-dir>
  printf '%s/state/branch-orphans\n' "$1"
}

# Mutant proof for the durable record: a merged head branch that is still on
# the remote after its deletion failed must be recorded for a later sweep.
# Dropping that record - the shape this repository shipped before, where the
# failure was one stderr line and nothing else - turns this test red.
test_failed_branch_deletion_is_recorded_for_a_later_sweep() {
  local case_dir rc record
  case_dir=$(make_case deletion-failure-recorded)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 0ff1ce0000000000000000000000000000ff1ce0
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/github-delete-branch-fails"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "deletion-failure-recorded: a landed merge must still exit zero"
  record=$(orphan_record_file "$case_dir")
  [ -f "$record" ] \
    || fail "deletion-failure-recorded: the failed deletion left no durable record"
  assert_grep "$GH_TEST_HEAD_BRANCH" "$record" \
    "deletion-failure-recorded: the record does not name the branch left behind"
  assert_grep 'https://github.com/example/repo/pull/82' "$record" \
    "deletion-failure-recorded: the record does not name the merged pull request"
  assert_grep 'example/repo' "$record" \
    "deletion-failure-recorded: the record does not name the repository to sweep"
  assert_grep 'recorded for a later sweep' "$case_dir/stderr" \
    "deletion-failure-recorded: the operator was not told the branch was recorded"
  pass "fm-pr-merge records a branch a failed deletion left behind"
}

# The established cause of the one leak watched live: a repository whose own
# delete_branch_on_merge is on removes the head ref within seconds of the
# merge, inside the window this script's guard reads occupy, so its DELETE can
# arrive at a ref the forge already removed. That is the outcome the step
# wanted, so it must be reported as such and must leave no record - recording
# it would queue a branch that does not exist for a sweep that can never
# succeed.
test_branch_the_forge_deleted_first_is_not_recorded_as_a_failure() {
  local case_dir rc
  case_dir=$(make_case deletion-lost-race-to-forge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 0ff1ce0000000000000000000000000000ff1ce0
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/github-delete-branch-fails"
  : > "$case_dir/github-branch-gone-after-delete"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "deletion-lost-race-to-forge: a landed merge must still exit zero"
  assert_grep "branch already gone: $GH_TEST_HEAD_BRANCH" "$case_dir/stdout" \
    "deletion-lost-race-to-forge: a branch the forge deleted first was not reported as gone"
  assert_no_grep 'could not delete branch' "$case_dir/stderr" \
    "deletion-lost-race-to-forge: a won race was reported as a deletion failure"
  [ ! -f "$(orphan_record_file "$case_dir")" ] \
    || fail "deletion-lost-race-to-forge: a branch that no longer exists was recorded for a sweep"
  pass "fm-pr-merge reports a branch the forge deleted first as gone, not as a failure"
}

# A transient failure on the post-delete-failure re-read (a 5xx, a rate limit,
# a network blip) is not a 404 and must not be read as proof the branch is
# gone: that would drop the durable record for a branch that is still on the
# remote, reopening exactly the leak this record exists to close.
test_gone_check_transient_failure_is_not_recorded_as_gone() {
  local case_dir rc record
  case_dir=$(make_case gone-check-transient)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 0ff1ce0000000000000000000000000000ff1ce0
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/github-delete-branch-fails"
  : > "$case_dir/github-branch-read-fails"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "gone-check-transient: a landed merge must still exit zero"
  assert_no_grep 'branch already gone' "$case_dir/stdout" \
    "gone-check-transient: a transient read failure was reported as the branch being gone"
  record=$(orphan_record_file "$case_dir")
  [ -f "$record" ] \
    || fail "gone-check-transient: a transient read failure dropped the durable record"
  assert_grep "$GH_TEST_HEAD_BRANCH" "$record" \
    "gone-check-transient: the record does not name the branch left behind"
  pass "fm-pr-merge does not read a transient gone-check failure as the branch being gone"
}

# A branch recorded by an earlier merge is retried by the next merge on the
# same repository, which is what turns the record into a swept branch rather
# than a list that only grows.
test_recorded_branch_is_swept_by_the_next_merge_on_that_repository() {
  local case_dir rc record
  case_dir=$(make_case recorded-branch-swept-by-next-merge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 0ff1ce0000000000000000000000000000ff1ce0
  : > "$case_dir/gh-axi.log"
  record=$(orphan_record_file "$case_dir")
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    fm-branch-orphan-v1 1700000000 github github.com example/repo \
    fm/left-behind https://github.com/example/repo/pull/7 > "$record"
  printf '{"merged_at":"2026-09-22T12:54:45Z","head":{"ref":"fm/left-behind","repo":{"full_name":"example/repo"}}}\n' \
    > "$case_dir/github-orphan-pr"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "recorded-branch-swept-by-next-merge: a landed merge must still exit zero"
  assert_grep 'branch deleted: fm/left-behind' "$case_dir/stdout" \
    "recorded-branch-swept-by-next-merge: the recorded branch was not swept"
  assert_grep 'api -X DELETE repos/example/repo/git/refs/heads/fm/left-behind' \
    "$case_dir/gh.log" \
    "recorded-branch-swept-by-next-merge: no delete was issued for the recorded branch"
  [ ! -f "$record" ] \
    || fail "recorded-branch-swept-by-next-merge: the swept branch kept its record"
  pass "fm-pr-merge sweeps a recorded branch on the next merge for that repository"
}

# The sweep re-reads the forge at the moment of deletion rather than trusting
# the record, because a record can be days old and a deletion is irreversible.
# A recorded branch whose pull request does not report merged is left alone and
# keeps its record.
test_sweep_never_deletes_a_branch_whose_pr_is_not_merged() {
  local case_dir rc record
  case_dir=$(make_case sweep-refuses-unmerged-record)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 0ff1ce0000000000000000000000000000ff1ce0
  : > "$case_dir/gh-axi.log"
  record=$(orphan_record_file "$case_dir")
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    fm-branch-orphan-v1 1700000000 github github.com example/repo \
    fm/never-landed https://github.com/example/repo/pull/7 > "$record"
  printf '{"merged_at":null,"head":{"ref":"fm/never-landed","repo":{"full_name":"example/repo"}}}\n' \
    > "$case_dir/github-orphan-pr"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/82 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "sweep-refuses-unmerged-record: a landed merge must still exit zero"
  assert_no_grep 'refs/heads/fm/never-landed' "$case_dir/gh.log" \
    "sweep-refuses-unmerged-record: a branch with no merged pull request was deleted"
  assert_grep 'fm/never-landed' "$record" \
    "sweep-refuses-unmerged-record: the unmerged branch lost its record instead of being kept"
  pass "the branch sweep never deletes a recorded branch whose pull request is not merged"
}

test_protected_head_branch_is_left_in_place() {
  local case_dir rc
  case_dir=$(make_case protected-branch-left-in-place)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" abad1deaabad1deaabad1deaabad1deaabad1dea
  : > "$case_dir/gh-axi.log"
  : > "$case_dir/github-branch-protected"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/83 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "protected-branch-left-in-place: a landed merge must still exit zero"
  assert_no_grep '/git/refs/heads/' "$case_dir/gh.log" \
    "protected-branch-left-in-place: a protected branch was deleted"
  assert_grep 'is a protected branch' "$case_dir/stderr" \
    "protected-branch-left-in-place: the protection was not reported"
  pass "fm-pr-merge never deletes a protected branch"
}

test_branch_base_of_open_pr_is_left_in_place() {
  local case_dir rc
  case_dir=$(make_case branch-base-of-open-pr)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 1eaf1eaf1eaf1eaf1eaf1eaf1eaf1eaf1eaf1eaf
  : > "$case_dir/gh-axi.log"
  printf '1\n' > "$case_dir/github-open-pr-count"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/84 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "branch-base-of-open-pr: a landed merge must still exit zero"
  assert_no_grep '/git/refs/heads/' "$case_dir/gh.log" \
    "branch-base-of-open-pr: the branch was deleted despite another open pull request"
  assert_grep 'is the base of 1 other open pull request(s)' "$case_dir/stderr" \
    "branch-base-of-open-pr: the open pull request was not reported"
  pass "fm-pr-merge never deletes a branch that is the base of another open pull request"
}

test_fork_head_branch_is_left_in_place() {
  local case_dir rc head=deadfa11deadfa11deadfa11deadfa11deadfa11
  case_dir=$(make_case fork-branch-left-in-place)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  : > "$case_dir/gh-axi.log"
  cat > "$case_dir/github-view.json" <<JSON
{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"$head","headRefName":"$GH_TEST_HEAD_BRANCH","isCrossRepository":true,"baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","name":"ci","status":"COMPLETED","conclusion":"SUCCESS"}]}
JSON

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/85 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "fork-branch-left-in-place: a landed merge must still exit zero"
  assert_no_grep '/git/refs/heads/' "$case_dir/gh.log" \
    "fork-branch-left-in-place: a fork's branch was deleted from the base repository"
  assert_grep 'lives in a fork' "$case_dir/stderr" \
    "fork-branch-left-in-place: the fork was not reported"
  pass "fm-pr-merge never deletes a pull request's fork branch"
}

test_gitlab_confirmed_merge_deletes_source_branch() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-deletes-source-branch)

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "gitlab-deletes-source-branch: merge should succeed"
  assert_grep 'branch deleted: fm/example-branch' "$case_dir/stdout" \
    "gitlab-deletes-source-branch: the source branch was not reported deleted"
  assert_grep "GITLAB_HOST=$MR_HOST api -X DELETE projects/group%2Fsubgroup%2Fproject/repository/branches/fm%2Fexample-branch" \
    "$case_dir/glab.log" \
    "gitlab-deletes-source-branch: the delete-branch API call was not made"
  pass "fm-pr-merge deletes the source branch after a confirmed GitLab merge"
}

# GitLab mirror of test_sweep_keeps_the_record_when_the_gone_check_fails_transiently:
# a transient failure on the post-delete-failure re-read (not a 404) must not
# be read as proof the branch is gone, or the durable record this fix exists
# to guarantee evaporates through the same window a won race is meant to use.
test_gitlab_deletion_failure_is_recorded_when_gone_check_fails_transiently() {
  local case_dir rc record
  case_dir=$(make_gitlab_case gitlab-gone-check-transient)
  : > "$case_dir/glab-delete-branch-fails"
  : > "$case_dir/glab-branch-read-fails"

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" "gitlab-gone-check-transient: a landed merge must still exit zero"
  assert_no_grep 'branch already gone' "$case_dir/stdout" \
    "gitlab-gone-check-transient: a transient read failure was reported as the branch being gone"
  record=$(orphan_record_file "$case_dir")
  [ -f "$record" ] \
    || fail "gitlab-gone-check-transient: a transient read failure dropped the durable record"
  assert_grep 'fm/example-branch' "$record" \
    "gitlab-gone-check-transient: the record does not name the branch left behind"
  pass "fm-pr-merge does not read a transient gone-check failure as the GitLab branch being gone"
}

# Mutant proof (GitLab side): an unconfirmed merge must leave the branch
# alone, the same guard test_unproved_github_merge_leaves_branch_alone proves
# for GitHub.
test_gitlab_unconfirmed_merge_leaves_branch_alone() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-unconfirmed-merge-leaves-branch)
  write_mr_json "$case_dir/mr-post.json" state=opened

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" \
    "gitlab-unconfirmed-merge-leaves-branch: an unconfirmed merge still exits zero while its poll stays armed"
  assert_no_grep '/repository/branches/' "$case_dir/glab.log" \
    "gitlab-unconfirmed-merge-leaves-branch: branch deletion ran without a confirmed merge"
  pass "fm-pr-merge never deletes a GitLab branch behind an unconfirmed merge"
}

test_gitlab_unreadable_project_id_leaves_branch_alone() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-unreadable-project-id target_project_id=null)

  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 0 "$rc" \
    "gitlab-unreadable-project-id: a landed merge must still exit zero"
  assert_no_grep '/repository/branches/' "$case_dir/glab.log" \
    "gitlab-unreadable-project-id: branch deletion ran despite an unreadable target project id"
  assert_grep 'lives in a forked project' "$case_dir/stderr" \
    "gitlab-unreadable-project-id: the unknown-fork case was not reported"
  pass "fm-pr-merge treats an unreadable GitLab project id as a fork, not as safe to delete"
}

test_gitlab_head_override_args_refuse_before_recording
test_gitlab_unreadable_project_id_leaves_branch_alone
test_secondmate_merge_reports_upward_once
test_secondmate_merge_reports_on_the_local_route
test_gitlab_merge_reports_upward
test_queued_gitlab_merge_leaves_the_poll_armed
test_failed_merge_reports_nothing
test_gitlab_refusal_reports_nothing
test_main_home_merge_leaves_a_durable_wake
test_queued_github_merge_leaves_the_poll_armed
test_distinct_merged_prs_keep_distinct_wakes
test_uncommitted_marker_retry_is_never_silent
test_secondmate_without_parent_binding_is_loud
test_absent_backlog_still_merges
test_external_hold_refuses_the_merge_until_unhold
test_external_hold_on_a_delivered_member_refuses_the_merge_until_unhold
test_unreadable_backlog_refuses_the_merge
test_unreadable_backend_config_refuses_the_merge
test_unreadable_user_backend_config_refuses_the_merge
test_untraversable_user_backend_config_directory_refuses_the_merge
test_absent_user_backend_config_directory_and_backlog_still_merge
test_backend_override_bypasses_unreadable_user_config
test_github_red_checks_refuse_and_allow_red_waives_named
test_github_draft_or_unreadable_draft_state_refuses
test_superseded_failed_check_run_no_longer_refuses
test_check_runs_never_supersede_status_contexts
test_current_failed_check_run_still_refuses
test_late_finishing_old_success_does_not_hide_current_failure
test_late_finishing_old_cancellation_is_superseded
test_unfinished_rerun_keeps_a_check_red
test_supersession_never_crosses_check_names
test_undated_runs_never_supersede
test_allow_red_still_waives_only_the_current_failure
test_allow_red_is_refused_while_away
test_allow_red_requires_one_separate_name
test_away_grant_and_yolo_and_hold_for_return
test_away_posture_refuses_asynchronous_merge_paths
test_away_plan_gated_403_does_not_block_the_merge
test_away_grant_does_not_bypass_red_or_identity
test_unreadable_away_record_refuses_merge
test_away_record_cannot_change_between_the_authority_read_and_the_merge
test_a_grant_revoked_before_the_merge_refuses_it
test_merge_refuses_when_the_away_record_cannot_be_locked
test_allow_red_refused_on_gitlab
test_verified_merge_deletes_head_branch_after_proof
test_unproved_github_merge_leaves_branch_alone
test_branch_deletion_failure_does_not_fail_a_landed_merge
test_failed_branch_deletion_is_recorded_for_a_later_sweep
test_branch_the_forge_deleted_first_is_not_recorded_as_a_failure
test_gone_check_transient_failure_is_not_recorded_as_gone
test_recorded_branch_is_swept_by_the_next_merge_on_that_repository
test_sweep_never_deletes_a_branch_whose_pr_is_not_merged
test_protected_head_branch_is_left_in_place
test_branch_base_of_open_pr_is_left_in_place
test_fork_head_branch_is_left_in_place
test_gitlab_confirmed_merge_deletes_source_branch
test_gitlab_deletion_failure_is_recorded_when_gone_check_fails_transiently
test_gitlab_unconfirmed_merge_leaves_branch_alone
test_validated_merge_names_the_proving_run
test_green_pr_without_a_validation_run_is_refused
test_run_at_an_older_head_is_refused
test_run_with_other_steps_skipped_still_merges
test_run_that_skipped_a_step_or_names_another_pr_is_refused
test_local_copy_run_proves_the_head_without_a_recorded_id
test_run_id_with_trailing_text_on_the_ready_line_still_proves_the_head
test_run_id_with_trailing_text_in_the_unbound_tier_still_proves_the_head
test_local_copy_run_is_read_before_other_pull_requests_run_ids
test_local_copy_other_branch_status_is_not_misattributed
test_same_url_reregistration_refreshes_the_receipt_to_a_newer_run
test_earlier_pr_still_merges_after_later_runs_evict_its_record
test_stale_run_pointer_and_wandering_local_copy_still_prove_the_head
test_receipt_never_overrules_a_record_that_still_answers
test_a_tampered_receipt_proves_nothing
test_unvalidated_waiver_is_explicit_and_attended_only
test_direct_pr_merges_only_on_an_explicit_instruction
test_task_without_a_mode_needs_the_validation_proof
test_gitlab_merge_request_needs_the_validation_proof
test_a_hanging_mock_turns_the_case_red_not_hung
test_a_proven_merge_moves_its_card_to_the_teams_completed_status
test_a_merge_leaves_an_already_completed_card_alone
test_a_linear_failure_never_fails_a_landed_merge
test_a_refused_merge_leaves_the_card_alone
test_one_of_several_pull_requests_moves_only_the_cards_its_title_names
test_a_single_pull_request_job_moves_every_card_it_delivers
test_a_longer_identifier_in_the_title_does_not_name_a_shorter_card
test_a_proven_merge_closes_the_items_github_issue
test_a_github_issue_failure_never_fails_a_landed_merge

# The leak gate (bin/fm-leak-check.sh): a hit anywhere the merge reads refuses
# before gh pr merge runs, and only an attended --allow-leak merges past it,
# recording its reason on the task first.
test_a_leak_refuses_the_merge_and_an_attended_waiver_records_its_reason() {
  local case_dir rc head
  head=acacacacacacacacacacacacacacacacacacacac
  case_dir=$(make_case github-leak-commit)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf '[{"sha":"%s","commit":{"message":"Tidy up\\n\\nAs the captain asked."}}]\n' "$head" \
    > "$case_dir/leak-commits.json"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/90 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-leak-commit: a leaking commit message must refuse"
  assert_grep "leak: commit ${head:0:12} message line 3: the word \"captain\": As the captain asked." \
    "$case_dir/stderr" "github-leak-commit: the commit message hit was not named"
  assert_grep 'would leak supervision text into the project' "$case_dir/stderr" \
    "github-leak-commit: the refusal was not stated"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "github-leak-commit: gh pr merge ran on a leaking PR"

  case_dir=$(make_case github-leak-diff)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  printf '%s\n' '--- a/README.md' '+++ b/README.md' '@@ -1 +1,2 @@' ' # App' \
    '+Request of 2026-10-15: "add the button"' > "$case_dir/leak-diff"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/91 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "github-leak-diff: a leaking added line must refuse"
  assert_grep 'leak: README.md:2: a dated quotation of a request' "$case_dir/stderr" \
    "github-leak-diff: the added line hit was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "github-leak-diff: gh pr merge ran on a leaking PR"

  case_dir=$(make_case github-leak-waiver-away)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  cp "$TMP_ROOT/github-leak-diff/leak-diff" "$case_dir/leak-diff"
  write_away_record "$case_dir" --grant task-x1
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/92 \
    --allow-leak 'the README quotes a customer request on purpose' \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 2 "$rc" "github-leak-waiver-away: --allow-leak must be refused while away"
  assert_grep '--allow-leak is attended-only' "$case_dir/stderr" \
    "github-leak-waiver-away: the refusal did not name attended-only"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "github-leak-waiver-away: gh pr merge ran while away"

  case_dir=$(make_case github-leak-waiver)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" "$head"
  cp "$TMP_ROOT/github-leak-diff/leak-diff" "$case_dir/leak-diff"
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/93 \
    --allow-leak 'the README quotes a customer request on purpose' \
    > "$case_dir/stdout" 2> "$case_dir/stderr" \
    || fail "github-leak-waiver: an attended waiver should merge"$'\n'"$(cat "$case_dir/stderr")"
  assert_logged_gh_merge "$case_dir" 93 example/repo --squash
  assert_grep 'leak_waiver=the README quotes a customer request on purpose' "$case_dir/state/task-x1.meta" \
    "github-leak-waiver: the reason was not recorded on the task"
  pass "fm-pr-merge refuses a leaking PR and merges past it only on a recorded attended --allow-leak"
}

test_a_gitlab_leak_refuses_the_merge() {
  local case_dir rc
  case_dir=$(make_gitlab_case gitlab-leak)
  printf '[{"new_path":"a.md","deleted_file":false,"diff":"@@ -1 +1,2 @@\\n keep\\n+Notes from firstmate\\n"}]\n' \
    > "$case_dir/leak-mr-diffs.json"
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "gitlab-leak: a leaking merge request must refuse"
  assert_grep 'leak: a.md:2: "firstmate": Notes from firstmate' "$case_dir/stderr" \
    "gitlab-leak: the added line hit was not named"
  [ -z "$(glab_merge_line "$case_dir/glab.log")" ] || fail "gitlab-leak: glab mr merge ran on a leaking merge request"
  pass "fm-pr-merge refuses a leaking GitLab merge request"
}

test_a_leak_refuses_the_merge_and_an_attended_waiver_records_its_reason
test_a_gitlab_leak_refuses_the_merge
