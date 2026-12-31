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
    REASON="started by push" "$@" bash "$REPO_ROOT/support/notify-slack.sh" >"$WORK/out" 2>&1 || rc=$?
  [ ! -f "$WORK/sent" ] || sent=$(jq -r .text "$WORK/sent")
  case "$sent" in
    *"$want"*) if [ "$rc" = "$code" ]; then ok "$name"; else bad "$name — exit $rc, expected $code"; fi ;;
    *)         bad "$name — '$want' missing in: $sent $(tail -1 "$WORK/out")" ;;
  esac
}

echo ">>> Slack message (support/notify-slack.sh)"
expect "nothing due: silent"                    "-"                          0 success skipped skipped
[ ! -f "$WORK/sent" ] || bad "a quiet day sent a message"
expect "published: said in plain words"         "🟢 Neu: PHP-Images veröffentlicht (8.4, 8.5)" 0 success success success
expect "published: the way into the projects"   "3. Die neue Version des Projekts ausrollen."  0 success success success
expect "published: job names stay out"          "*Technische Details*
PHP-Versionen in diesem Lauf: 8.4, 8.5
Grund: Änderung in den Hauptzweig übernommen
<https://run|Lauf öffnen>" 0 success success success
expect "reason: started by hand"                "Grund: von Hand gestartet" 0 success success success REASON="started by workflow_dispatch"
expect "reason: daily check, one per version"   "Grund: 8.4: neues offizielles PHP-Image (arm64); 8.5: schwere Sicherheitslücke, für die es eine Korrektur gibt" \
  0 success success success REASON="8.4: new PHP base image (arm64);8.5: CRITICAL/HIGH with an available fix"
expect "check failed: reported, no versions"    "*Technische Details*
Gescheitert: Suche nach veralteten Images (check)
<https://run|Lauf öffnen>" 0 failure skipped skipped VERSIONS= REASON=
expect "tests failed: nothing published"        "🔴 Kritisch: PHP-Images nicht veröffentlicht" 0 success failure skipped
expect "publish failed: possibly half done"     "🔴 Kritisch: PHP-Images nur teilweise veröffentlicht" 0 success success failure
expect "only the pin report failed: published"  "🔴 Kritisch: Lauf gescheitert, PHP-Images trotzdem veröffentlicht" 0 success success success RESULTS='{"pins":{"result":"failure"}}'
expect "unknown job: its name is enough"        "Gescheitert: scan"          0 success success success RESULTS='{"scan":{"result":"cancelled"}}'
expect "newer pin on a quiet day: reported"     "🟡 Warnung: Neuere Version verfügbar (redis 6.5.0, composer 2.9.1)" \
  0 success skipped skipped VERSIONS='[]' REASON= NEW_PINS="redis 6.5.0 available; composer 2.9.1 available"
expect "newer pin and a failure: both, details once at the end" "die Meldung kommt nicht wieder.

*Technische Details*
PHP-Versionen in diesem Lauf: 8.4, 8.5
Grund: Änderung in den Hauptzweig übernommen
Gescheitert: Bauen und Testen (build-test)" 0 success failure skipped NEW_PINS="redis 6.5.0 available"
expect "Slack does not take it: error"          "veröffentlicht"             22 success success success CURL_EXIT=22
expect "no webhook: warns, does not fail"       "-"                          0 success success success SLACK_WEBHOOK_URL=
if grep -q '::warning::' "$WORK/out"; then ok "no webhook: the warning is visible"; else bad "no warning without a webhook"; fi

echo; echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
