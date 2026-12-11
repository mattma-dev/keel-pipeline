#!/usr/bin/env bash
# Timestamps on saved research, so old knowledge is researched again instead of trusted.
#
#   keel-context.sh stamp <file> <path> [path ...]
#       write (or replace) the file's front matter: when it was written, the base-branch commit it
#       describes, and the repo-relative code paths it covers (e.g. feature/journal)
#   keel-context.sh check <file>
#       print "fresh" (exit 0) or "stale: <reason>" (exit 1). Stale means any of:
#         - no timestamp
#         - older than context_max_age_days (config, default 90)
#         - its commit is no longer in the repository
#         - more than context_max_changed_lines (config, default 300) changed in its paths since then
#   keel-context.sh check-all
#       one line per file in the knowledge base (<store>/context/), "<file> fresh|stale: <reason>"
#
# Front matter written by stamp:
#   ---
#   updated: 2026-10-23T18:59:00Z
#   updated_epoch: 1792781940
#   commit: <sha of the base branch when written>
#   paths: feature/journal core/data
#   ---
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

root="$(keel_main_root)"
store="$(keel_store)"
base="$(keel_cfg base_branch main)"
max_days="$(keel_cfg context_max_age_days 90)"
max_lines="$(keel_cfg context_max_changed_lines 300)"

base_ref() {
  if git -C "$root" rev-parse --verify --quiet "origin/$base" >/dev/null; then echo "origin/$base"; else echo "$base"; fi
}

meta() {   # value of a front-matter key, or empty
  [ -f "$1" ] || return 0
  awk -v k="$2" 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit} NR>1 { if (index($0, k": ")==1) { print substr($0, length(k)+3); exit } }' "$1"
}

body() {   # the file without its front matter
  if [ "$(head -1 "$1")" = "---" ]; then awk 'NR==1 {next} f {print; next} $0=="---" {f=1}' "$1"; else cat "$1"; fi
}

stamp() {
  local file="$1"; shift
  [ -f "$file" ] || keel_die "no such file: $file"
  [ $# -gt 0 ] || keel_die "stamp needs at least one code path (use . for the whole repo)"
  local sha tmp
  git -C "$root" fetch --quiet origin "$base" 2>/dev/null || true
  sha="$(git -C "$root" rev-parse "$(base_ref)")"
  tmp="$(mktemp)"
  {
    echo "---"
    echo "updated: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "updated_epoch: $(date +%s)"
    echo "commit: $sha"
    echo "paths: $*"
    echo "---"
    body "$file"
  } > "$tmp"
  mv "$tmp" "$file"
  echo "stamped $(basename "$file") at ${sha:0:12}"
}

check() {
  local file="$1" epoch sha paths age changed
  [ -f "$file" ] || { echo "stale: missing"; return 1; }
  epoch="$(meta "$file" updated_epoch)"; sha="$(meta "$file" commit)"; paths="$(meta "$file" paths)"
  [ -n "$epoch" ] || { echo "stale: no timestamp"; return 1; }
  age=$(( ($(date +%s) - epoch) / 86400 ))
  [ "$age" -le "$max_days" ] || { echo "stale: ${age} days old (limit ${max_days})"; return 1; }
  [ -n "$sha" ] && git -C "$root" cat-file -e "$sha^{commit}" 2>/dev/null \
    || { echo "stale: its commit is no longer in the repository"; return 1; }
  git -C "$root" fetch --quiet origin "$base" 2>/dev/null || true
  # shellcheck disable=SC2086  # paths is a space-separated list on purpose
  changed="$(git -C "$root" diff --numstat "$sha" "$(base_ref)" -- ${paths:-.} | awk '$1 != "-" {n += $1 + $2} END {print n + 0}')"
  [ "$changed" -le "$max_lines" ] || { echo "stale: ${changed} lines changed in ${paths:-.} since it was written (limit ${max_lines})"; return 1; }
  echo "fresh (${age} days old, ${changed} lines changed since)"
}

check_all() {
  local f any=0
  for f in "$store"/context/*.md; do
    [ -f "$f" ] || continue
    [ "$(basename "$f")" = index.md ] && continue
    any=1
    printf '%s %s\n' "$(basename "$f")" "$(check "$f" || true)"
  done
  [ "$any" = 1 ] || echo "(knowledge base is empty)"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  stamp)     [ $# -ge 2 ] || keel_die "usage: stamp <file> <path> [path ...]"; stamp "$@" ;;
  check)     [ $# -ge 1 ] || keel_die "usage: check <file>"; check "$1" ;;
  check-all) check_all ;;
  *) keel_die "usage: keel-context.sh stamp|check|check-all ..." ;;
esac
