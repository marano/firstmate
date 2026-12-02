#!/usr/bin/env bash
# Report that a GitHub pull request left its merge queue without merging.
# bin/fm-watch.sh runs this beside the merge poll (bin/fm-pr-poll.sh), only for
# a pull request this home put in a merge queue (bin/fm-pr-lib.sh owns that
# record) and only while the merge poll itself stays silent. It is separate from
# the merge poll because that poll's bytes authenticate every armed watch.
#
# It prints exactly one line,
#   merge-queue-removed <url> at=<removal time> reason=<GitHub's reason>
# when the pull request is open or closed, neither merged nor queued, its newest
# merge-queue timeline event is a removal for any reason but "merged", and that
# removal's time differs from the already-reported one passed in. The caller
# records the printed time, so each removal wakes once and a later one wakes
# again. Every other observation, including every error and unreadable or
# unknown value, prints nothing, so a failed lookup is never read as a removal.
#
# Usage: fm-pr-queue-poll.sh <pr-url> <reported-removal-time|->
set -u
LC_ALL=C
export LC_ALL

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"

[ "$#" -eq 2 ] || exit 0
reported=$2
fm_pr_url_parse "$1" || exit 0
[ "$FM_PR_PROVIDER" = github ] || exit 0

# shellcheck disable=SC2016  # GraphQL variables are literal query syntax.
fields=$(gh api graphql \
  -f query='query($owner:String!,$repo:String!,$number:Int!){repository(owner:$owner,name:$repo){pullRequest(number:$number){state merged isInMergeQueue timelineItems(last:1,itemTypes:[ADDED_TO_MERGE_QUEUE_EVENT,REMOVED_FROM_MERGE_QUEUE_EVENT]){nodes{__typename ... on RemovedFromMergeQueueEvent{createdAt reason}}}}}}' \
  -f "owner=$FM_PR_OWNER" -f "repo=$FM_PR_REPO" -F "number=$FM_PR_NUMBER" \
  --jq '.data.repository.pullRequest | "state=\(.state)", "merged=\(.merged)", "queued=\(.isInMergeQueue)", (.timelineItems.nodes | last | "event=\(.__typename)", "at=\(.createdAt)", "reason=\(.reason // "" | gsub("[\r\n]+"; " "))")' \
  2>/dev/null) || exit 0

state='' merged='' queued='' event='' at='' reason=''
while IFS= read -r line; do
  case "$line" in
    state=*) state=${line#state=} ;;
    merged=*) merged=${line#merged=} ;;
    queued=*) queued=${line#queued=} ;;
    event=*) event=${line#event=} ;;
    at=*) at=${line#at=} ;;
    reason=*) reason=${line#reason=} ;;
  esac
done <<FIELDS
$fields
FIELDS

case "$state" in OPEN|CLOSED) ;; *) exit 0 ;; esac
[ "$merged" = false ] || exit 0
[ "$queued" = false ] || exit 0
[ "$event" = RemovedFromMergeQueueEvent ] || exit 0
[[ "$at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || exit 0
[ "$at" != "$reported" ] || exit 0
[ "$reason" != merged ] || exit 0
reason=${reason//[^[:print:]]/ }
reason=${reason:0:200}
printf 'merge-queue-removed %s at=%s reason=%s\n' "$FM_PR_URL" "$at" "${reason:-not given}"
exit 0
