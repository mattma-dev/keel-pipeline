#!/usr/bin/env bash
# SessionStart hook: tells a Keel session where its own transcript is, so stage token usage can be
# recorded (keel-usage.sh). Prints one line only in repositories set up for Keel; silent elsewhere.
set -u
input="$(cat)"
path="$(printf '%s' "$input" | tr -d '\n' | grep -o '"transcript_path"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 \
  | sed -E 's/^"[^"]*"[[:space:]]*:[[:space:]]*"//; s/"$//')"
[ -n "$path" ] || exit 0
. "$(dirname "$0")/keel-lib.sh"
git rev-parse --git-dir >/dev/null 2>&1 || exit 0
[ -f "$(keel_store)/config.yaml" ] || exit 0
echo "Keel: this session's transcript is $path"
exit 0
