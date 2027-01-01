#!/bin/bash
# ---------------------------------------------------------------------------
# check-due.sh — which PHP versions need a rebuild for security reasons
# ---------------------------------------------------------------------------
# Prints a JSON array of due versions on stdout, everything else on stderr.
# A version is due when the published phpweb image (the superset of cli and
# fpm) no longer sits on the current official PHP base, or when Trivy finds a
# CRITICAL/HIGH in it that has a fix.
#
# The base is compared by its layers, not by its index digest: the digest also
# moves when an architecture we do not build is refreshed. Both architectures
# are compared because the official images appear hours apart.
#
# Any failed or empty lookup aborts with a non-zero exit. "Could not look" must
# never read as "nothing to do".
#
# Called via `make check-due`, which exports the values from .env.
set -euo pipefail

: "${DOCKER_HUB:?}" "${IMAGE_NAME_WEB:?}" "${ALPINE_VERSION:?}" "${PHP_VERSIONS:?}" "${TRIVY_IMAGE:?}"

# The Makefile exports the name of its build builder, which does not exist in the
# `check` job, and buildx refuses even a plain lookup then. Nothing is built here.
unset BUILDX_BUILDER

ARCHS="amd64 arm64"
FIXABLE=10 # own exit code, so a scanner error (1) is not taken for a finding

WORK=$(mktemp -d)
CACHE_VOLUME=check-due-trivy-$$
cleanup() {
  rm -rf "$WORK"
  docker volume rm "$CACHE_VOLUME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

log() { echo "$*" >&2; }
die() { log "❌ $*"; exit 1; }

# One manifest request per image and architecture instead of one per platform
# in the index: Docker Hub counts every one of them against the pull limit.
arch_digest() { # <index json> <arch>
  jq -er --arg arch "$2" \
    '[.manifests[] | select(.platform.os == "linux" and .platform.architecture == $arch)][0].digest' <<<"$1"
}

layers() { # <repo@digest>
  docker buildx imagetools inspect "$1" --format '{{json .Image}}' \
    | jq -ec '.rootfs.diff_ids | select(length > 0)'
}

base_moved() { # <base repo> <base index> <own repo> <own index> <arch>
  local base own base_layers own_layers
  base=$(arch_digest "$2" "$5") || die "no $5 manifest in $1"
  own=$(arch_digest "$4" "$5") || die "no $5 manifest in $3"
  base_layers=$(layers "$1@$base") || die "cannot read the layers of $1@$base"
  own_layers=$(layers "$3@$own") || die "cannot read the layers of $3@$own"
  ! jq -en --argjson base "$base_layers" --argjson own "$own_layers" \
    '$own[:($base | length)] == $base' >/dev/null
}

# Scans an exported archive: Trivy gets neither the Docker socket nor the
# registry login. amd64 only, like the gate in ci.yml.
fixable_cve() { # <repo@digest>
  local rc=0
  docker pull --quiet --platform linux/amd64 "$1" >&2 || die "cannot pull $1"
  docker save -o "$WORK/image.tar" "$1" || die "cannot export $1"
  docker run --rm -v "$WORK:/scan:ro" -v "$CACHE_VOLUME:/root/.cache/trivy" "$TRIVY_IMAGE" \
    image --input /scan/image.tar --scanners vuln --severity CRITICAL,HIGH \
    --ignore-unfixed --no-progress --exit-code "$FIXABLE" >&2 || rc=$?
  docker rmi "$1" >/dev/null 2>&1 || true
  case $rc in
    0)          return 1 ;;
    "$FIXABLE") return 0 ;;
    *)          die "Trivy failed on $1 (exit $rc)" ;;
  esac
}

reason_for() { # <php version> — prints the reason, nothing when up to date
  local base_repo=php base_tag="$1-fpm-alpine$ALPINE_VERSION"
  local own_repo="$DOCKER_HUB/$IMAGE_NAME_WEB" base_index own_index arch own
  base_index=$(docker buildx imagetools inspect --raw "$base_repo:$base_tag") || die "cannot read $base_repo:$base_tag"
  own_index=$(docker buildx imagetools inspect --raw "$own_repo:$1") || die "cannot read $own_repo:$1"

  for arch in $ARCHS; do
    if base_moved "$base_repo" "$base_index" "$own_repo" "$own_index" "$arch"; then
      echo "new PHP base image ($arch)"
      return
    fi
  done

  own=$(arch_digest "$own_index" amd64) || die "no amd64 manifest in $own_repo"
  if fixable_cve "$own_repo@$own"; then
    echo "CRITICAL/HIGH with an available fix"
  fi
}

due=()
for version in $PHP_VERSIONS; do
  # An assignment, so that `die` inside the subshell ends the script here.
  reason=$(reason_for "$version")
  if [ -n "$reason" ]; then
    log "🔧 $version is due: $reason"
    due+=("$version")
  else
    log "✅ $version is up to date"
  fi
done

jq -cn '$ARGS.positional' --args ${due[@]+"${due[@]}"}
