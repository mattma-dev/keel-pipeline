#!/usr/bin/env bash
# Read one value from the repository's Keel config.yaml.
#   keel-cfg.sh get <key> [default]
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
case "${1:-}" in
  get) [ -n "${2:-}" ] || keel_die "usage: get <key> [default]"; keel_cfg "$2" "${3:-}" ;;
  *) keel_die "usage: keel-cfg.sh get <key> [default]" ;;
esac
