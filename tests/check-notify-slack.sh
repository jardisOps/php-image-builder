#!/bin/bash
# ---------------------------------------------------------------------------
# check-notify-slack.sh — when support/notify-slack.sh speaks up
# ---------------------------------------------------------------------------
# Runs the real script against a stand-in for `curl` that records the message.
# No Slack needed.
set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ❌ $1"; FAIL=$((FAIL + 1)); }

mkdir "$WORK/bin"
cat > "$WORK/bin/curl" <<'STUB'
#!/bin/bash
cat > "$SENT"
exit "${CURL_EXIT:-0}"
STUB
chmod +x "$WORK/bin/curl"

results() { # <check> <build-test> <publish>
  printf '{"check":{"result":"%s"},"build-test":{"result":"%s"},"publish":{"result":"%s"}}' "$@"
}
expect() { # <case> <text in the message, - for none> <exit code> <check> <build-test> <publish> [VAR=value ...]
  local name=$1 want=$2 code=$3 res rc=0 sent=-
  res=$(results "$4" "$5" "$6"); local publish=$6; shift 6
  rm -f "$WORK/sent"
  env PATH="$WORK/bin:$PATH" SENT="$WORK/sent" RESULTS="$res" PUBLISH_RESULT="$publish" \
    RUN_URL=https://run SLACK_WEBHOOK_URL=https://hook VERSIONS='["8.4","8.5"]' \
    REASON="new PHP base image" "$@" bash "$REPO_ROOT/support/notify-slack.sh" >"$WORK/out" 2>&1 || rc=$?
  [ ! -f "$WORK/sent" ] || sent=$(jq -r .text "$WORK/sent")
  case "$sent" in
    *"$want"*) if [ "$rc" = "$code" ]; then ok "$name"; else bad "$name — exit $rc, expected $code"; fi ;;
    *)         bad "$name — '$want' missing in: $sent $(tail -1 "$WORK/out")" ;;
  esac
}

echo ">>> Slack message (support/notify-slack.sh)"
expect "nothing due: silent"                    "-"                          0 success skipped skipped
[ ! -f "$WORK/sent" ] || bad "a quiet day sent a message"
expect "published: versions"                    "published:* 8.4, 8.5"       0 success success success
expect "published: reason"                      "Reason: new PHP base image" 0 success success success
expect "check failed: reported"                 "run failed* (check)"        0 failure skipped skipped
expect "tests failed: nothing published"        "Nothing was published"      0 success failure skipped
expect "publish failed: possibly half done"     "Some versions may be"       0 success success failure
expect "only the pin report failed: published"  "were published all the same" 0 success success success RESULTS='{"pins":{"result":"failure"}}'
expect "newer pin on a quiet day: reported"     "redis 6.5.0"                0 success skipped skipped NEW_PINS="redis 6.5.0 available"
expect "Slack does not take it: error"          "published"                  22 success success success CURL_EXIT=22
expect "no webhook: warns, does not fail"       "-"                          0 success success success SLACK_WEBHOOK_URL=
if grep -q '::warning::' "$WORK/out"; then ok "no webhook: the warning is visible"; else bad "no warning without a webhook"; fi

echo; echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
