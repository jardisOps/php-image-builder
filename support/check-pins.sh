#!/bin/bash
# ---------------------------------------------------------------------------
# check-pins.sh — newer releases of the parts we pin by hand
# ---------------------------------------------------------------------------
# PECL extensions and Composer are compiled in or copied as single files, so
# Trivy does not see them and no rebuild moves them. The Alpine line belongs
# here too: Docker builds the PHP images only for the newest lines, and on a
# dropped one `make check-due` keeps reading "up to date" while PHP fixes stop
# arriving.
#
# Prints one line per part that is behind, "<name> <new> available (pinned:
# <old>)", and nothing else on stdout. Reports only: raising a pin stays a
# decision in .env.
#
# Called via `make check-pins`, which exports the values from .env.
set -euo pipefail

die() { echo "❌ $*" >&2; exit 1; }
fetch() { curl -fsS --max-time 30 --retry 3 "$1"; }

report() { # <name> <pinned> <newest>
  [[ "$3" =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "no usable version for $1: '$3'"
  if [ "$2" != "$3" ]; then
    echo "$1 $3 available (pinned: $2)"
  fi
}

for extension in apcu redis xdebug pcov amqp rdkafka; do
  pin="$(tr '[:lower:]' '[:upper:]' <<<"$extension")_VERSION"
  newest=$(fetch "https://pecl.php.net/rest/r/$extension/stable.txt") || die "cannot read the PECL release of $extension"
  report "$extension" "${!pin:?}" "$newest"
done

newest=$(fetch https://getcomposer.org/versions | jq -er '.stable[0].version') || die "cannot read the Composer release"
report composer "${COMPOSER_VERSION:?}" "$newest"

# The list Docker builds the official images from, not Alpine's own releases: a
# line counts only once there is a PHP image on it.
newest=$(fetch https://raw.githubusercontent.com/docker-library/official-images/master/library/php \
  | grep -oE 'fpm-alpine[0-9]+\.[0-9]+' | sed 's/^fpm-alpine//' | sort -uV | tail -n 1) \
  || die "cannot read the Alpine lines of the PHP images"
report alpine "${ALPINE_VERSION:?}" "$newest"
