#!/bin/bash
# ---------------------------------------------------------------------------
# notify-slack.sh — tell Slack what a publishing run did
# ---------------------------------------------------------------------------
# Speaks up in three cases: images were published, a job failed, or a pinned
# part has a newer release. A run with nothing to do stays silent. All values
# come from the `notify` job in ci.yml.
#
# Without SLACK_WEBHOOK_URL it warns and succeeds, so a fork can run the
# workflow; a message that cannot be delivered fails.
set -euo pipefail

: "${RESULTS:?}" "${PUBLISH_RESULT:?}" "${RUN_URL:?}"

lines=()
failed=$(jq -r '[to_entries[] | select(.value.result == "failure" or .value.result == "cancelled") | .key] | join(", ")' <<<"$RESULTS")

if [ -n "$failed" ]; then
  lines+=(":red_circle: *PHP images: the run failed* ($failed)")
  case "$PUBLISH_RESULT" in
    skipped) lines+=("Nothing was published, the previous images stay in place.") ;;
    success) lines+=("The images were published all the same.") ;;
    *)       lines+=("Some versions may be published already, others not.") ;;
  esac
elif [ "$PUBLISH_RESULT" = "success" ]; then
  lines+=(":white_check_mark: *PHP images published:* $(jq -r 'join(", ")' <<<"${VERSIONS:?}")")
  lines+=("Reason: ${REASON:?}")
  lines+=("Projects get them with their next build on the new dated tag.")
fi
if [ -n "${NEW_PINS:-}" ]; then
  lines+=(":arrow_up: *Newer release of a pinned part:* $NEW_PINS")
fi

if [ ${#lines[@]} -eq 0 ]; then
  echo "Nothing to report."
  exit 0
fi
lines+=("<$RUN_URL|Open the run>")
text=$(printf '%s\n' "${lines[@]}")
echo "$text"

if [ -z "${SLACK_WEBHOOK_URL:-}" ]; then
  echo "::warning::SLACK_WEBHOOK_URL is not set, the message above was not sent."
  exit 0
fi
# The URL is the credential: it goes in through stdin, not the process list.
jq -n --arg text "$text" '{text: $text}' \
  | curl -fsS --max-time 30 --retry 3 -H 'Content-Type: application/json' --data-binary @- \
      --config <(printf 'url = "%s"\n' "$SLACK_WEBHOOK_URL") >/dev/null
