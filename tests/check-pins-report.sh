#!/bin/bash
# ---------------------------------------------------------------------------
# check-pins-report.sh — the report of support/check-pins.sh
# ---------------------------------------------------------------------------
# Runs the real script against a stand-in for `curl` that answers from
# variables, so no network is needed. Covers the Alpine line and, above all,
# that a list without usable tags never reads as "nothing newer".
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
case "${*: -1}" in
  https://pecl.php.net/rest/r/*/stable.txt) echo 1.0.0 ;;
  https://getcomposer.org/versions)         echo '{"stable":[{"version":"2.0.0"}]}' ;;
  */docker-library/official-images/*/php)   [ -z "${LIST_DOWN:-}" ] || { echo "HTTP 503" >&2; exit 22; }
                                            printf '%b' "$PHP_LIST" ;;
  *)                                        echo "unexpected call: curl $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$WORK/bin/curl"

LIST='Tags: 8.5.1-fpm-alpine3.10, 8.5-fpm-alpine3.10, 8.5-fpm-alpine\nTags: 8.5.1-fpm-alpine3.9, 8.5-fpm-alpine3.9\nTags: 8.5.1-cli-alpine3.11\n'

report() { # [VAR=value ...] — prints the report and the exit code
  local out rc=0
  out=$(env PATH="$WORK/bin:$PATH" APCU_VERSION=1.0.0 REDIS_VERSION=1.0.0 XDEBUG_VERSION=1.0.0 \
        PCOV_VERSION=1.0.0 AMQP_VERSION=1.0.0 RDKAFKA_VERSION=1.0.0 COMPOSER_VERSION=2.0.0 \
        ALPINE_VERSION=3.10 PHP_LIST="$LIST" "$@" \
        bash "$REPO_ROOT/support/check-pins.sh" 2>"$WORK/err") || rc=$?
  echo "$out|$rc"
}
expect() { # <case> <expected> [VAR=value ...]
  local name=$1 want=$2 got; shift 2
  got=$(report "$@")
  if [ "$got" = "$want" ]; then ok "$name ($want)"; else bad "$name — expected '$want', got '$got': $(tail -1 "$WORK/err")"; fi
}

echo ">>> Report of newer releases (support/check-pins.sh)"
expect "all pins current: nothing to report"             '|0'
expect "older Alpine line, 3.10 counts as newer than 3.9" 'alpine 3.10 available (pinned: 3.9)|0' ALPINE_VERSION=3.9
expect "list does not answer: error, not silence"        '|1' LIST_DOWN=1
expect "list without fpm-alpine tags: error, not silence" '|1' PHP_LIST='Tags: 8.5-fpm-trixie\n'

echo; echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
