#!/bin/bash
# ---------------------------------------------------------------------------
# check-due-decision.sh — the decision in support/check-due.sh
# ---------------------------------------------------------------------------
# Runs the real script against a stand-in for `docker` that answers from
# variables, so no registry and no image is needed. Covers both reasons for a
# rebuild and, above all, that a failed lookup never reads as "up to date".
set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()  { echo "  ✅ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ❌ $1"; FAIL=$((FAIL + 1)); }

mkdir "$WORK/bin"
cat > "$WORK/bin/docker" <<'STUB'
#!/bin/bash
[ -z "${BUILDX_BUILDER:-}" ] || { echo "no builder \"$BUILDX_BUILDER\" found" >&2; exit 1; }
index='{"manifests":[{"digest":"sha256:amd64","platform":{"os":"linux","architecture":"amd64"}},{"digest":"sha256:arm64","platform":{"os":"linux","architecture":"arm64"}}]}'
case "$*" in
  "buildx imagetools inspect --raw "*) [ -z "${HUB_DOWN:-}" ] || { echo "429 Too Many Requests" >&2; exit 1; }
                                       echo "$index" ;;
  *"inspect php@sha256:amd64 "*)       echo "{\"rootfs\":{\"diff_ids\":${BASE_AMD64:-[\"a\",\"b\"]}}}" ;;
  *"inspect php@sha256:arm64 "*)       echo "{\"rootfs\":{\"diff_ids\":${BASE_ARM64:-[\"a\",\"b\"]}}}" ;;
  *"imagetools inspect hub/web@"*)     echo '{"rootfs":{"diff_ids":["a","b","own"]}}' ;;
  "run "*)                             exit "${TRIVY_EXIT:-0}" ;;
  "pull "*)                            exit "${PULL_EXIT:-0}" ;;
  "save "*|"rmi "*|"volume "*)         ;;
  *)                                   echo "unexpected call: docker $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$WORK/bin/docker"

decide() { # [VAR=value ...] — prints the answer and the exit code
  local out rc=0
  out=$(env PATH="$WORK/bin:$PATH" DOCKER_HUB=hub IMAGE_NAME_WEB=web ALPINE_VERSION=3 \
        PHP_VERSIONS="8.4 8.5" TRIVY_IMAGE=trivy "$@" \
        bash "$REPO_ROOT/support/check-due.sh" 2>"$WORK/err") || rc=$?
  echo "$out|$rc"
}
expect() { # <case> <expected> [VAR=value ...]
  local name=$1 want=$2 got; shift 2
  got=$(decide "$@")
  if [ "$got" = "$want" ]; then ok "$name ($want)"; else bad "$name — expected '$want', got '$got': $(tail -1 "$WORK/err")"; fi
}

echo ">>> Rebuild decision (support/check-due.sh)"
expect "same base, no finding: nothing due"          '[]|0'
expect "new base on amd64: due"                      '["8.4","8.5"]|0' BASE_AMD64='["a","new"]'
expect "new base on arm64 only: due"                 '["8.4","8.5"]|0' BASE_ARM64='["a","new"]'
expect "fixable CVE: due"                            '["8.4","8.5"]|0' TRIVY_EXIT=10
expect "builder of the Makefile is missing: no matter" '[]|0' BUILDX_BUILDER=missing
expect "registry does not answer: error, not '[]'"   '|1' HUB_DOWN=1
expect "base without layers: error, not '[]'"        '|1' BASE_AMD64='[]'
expect "image cannot be pulled: error, not '[]'"     '|1' PULL_EXIT=1
expect "scanner fails: error, not a finding"         '|1' TRIVY_EXIT=1

echo; echo "  passed: $PASS   failed: $FAIL"
[ "$FAIL" -eq 0 ]
