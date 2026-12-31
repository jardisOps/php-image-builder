#!/bin/bash
# ---------------------------------------------------------------------------
# notify-slack.sh — tell Slack what a publishing run did
# ---------------------------------------------------------------------------
# Speaks up in three cases: images were published, a job failed, or a pinned
# part has a newer release. A run with nothing to do stays silent. All values
# come from the `notify` job in ci.yml.
#
# Plain words first, then the steps, the technical part last. Every text is in
# notify-slack.de.json; another language is another file like it. A job or a
# reason without a text there appears as it came in.
#
# Without SLACK_WEBHOOK_URL it warns and succeeds, so a fork can run the
# workflow; a message that cannot be delivered fails.
set -euo pipefail

: "${RESULTS:?}" "${PUBLISH_RESULT:?}" "${RUN_URL:?}"

cases=()
failed=$(jq -c '[to_entries[] | select(.value.result == "failure" or .value.result == "cancelled") | .key]' <<<"$RESULTS")

if [ "$failed" != "[]" ]; then
  case "$PUBLISH_RESULT" in
    skipped) cases+=(failed_nothing) ;;
    success) cases+=(failed_published) ;;
    *)       cases+=(failed_partly) ;;
  esac
elif [ "$PUBLISH_RESULT" = "success" ]; then
  : "${VERSIONS:?}" "${REASON:?}"
  cases+=(published)
fi
if [ -n "${NEW_PINS:-}" ]; then
  cases+=(new_pins)
fi

if [ ${#cases[@]} -eq 0 ]; then
  echo "Nothing to report."
  exit 0
fi

# The versions are empty when the check failed and [] on a quiet day; the
# reason belongs to them.
text=$(jq -r --argjson failed "$failed" --argjson versions "${VERSIONS:-[]}" \
  --arg reason "${REASON:-}" --arg pins "${NEW_PINS:-}" --arg url "$RUN_URL" '
  . as $t
  | ($versions | join(", ")) as $versions
  | ($pins | gsub(" available"; "") | gsub("; "; ", ")) as $pins
  | (reduce ($t.reasons | to_entries[]) as $r ($reason; split($r.key) | join($r.value))
      | split(";") | join("; ")) as $reason
  | [ $ARGS.positional[] | $t.cases[.]
      | "*\(.title)*\n\n\(.text)\n\n*\($t.stepsTitle)*\n"
        + ([.steps | to_entries[] | "\(.key + 1). \(.value)"] | join("\n"))
      | gsub("\\{versions\\}"; $versions) | gsub("\\{pins\\}"; $pins) ]
    + [ [ "*\($t.detailsTitle)*",
          (select($versions != "") | $t.versions + $versions),
          (select($versions != "" and $reason != "") | $t.reason + $reason),
          (select($failed != []) | $t.failed
            + ([$failed[] | if $t.jobs[.] then "\($t.jobs[.]) (\(.))" else . end] | join(", "))),
          "<\($url)|\($t.run)>" ] | join("\n") ]
  | join("\n\n")' "$(dirname -- "$0")/notify-slack.de.json" --args "${cases[@]}")
echo "$text"

if [ -z "${SLACK_WEBHOOK_URL:-}" ]; then
  echo "::warning::SLACK_WEBHOOK_URL is not set, the message above was not sent."
  exit 0
fi
# The URL is the credential: it goes in through stdin, not the process list.
jq -n --arg text "$text" '{text: $text}' \
  | curl -fsS --max-time 30 --retry 3 -H 'Content-Type: application/json' --data-binary @- \
      --config <(printf 'url = "%s"\n' "$SLACK_WEBHOOK_URL") >/dev/null
