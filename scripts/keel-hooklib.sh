#!/usr/bin/env bash
# shellcheck disable=SC2154  # input, agent_type and hook_cwd are set by the hook that sources this
# Helpers shared by Keel's hooks. Source it after reading the hook input into $input.
# POSIX tools only, so it works on a stock macOS install.

# String value of a JSON key, with escaped quotes handled (so a value can't end early or be spoofed),
# unescaped. Newline escapes become command separators, which is what matters for command checks.
json_field() {
  printf '%s' "$input" | tr -d '\n' \
    | grep -oE "\"$1\"[[:space:]]*:[[:space:]]*\"([^\"\\\\]|\\\\.)*\"" | head -1 \
    | sed -E 's/^"[^"]*"[[:space:]]*:[[:space:]]*"//; s/"$//' \
    | sed -e 's/\\n/ ; /g' -e 's/\\t/ /g' -e 's/\\"/"/g' -e 's/\\\\/\\/g'
}

# Canonical absolute path: duplicate slashes collapsed and symlinks in the existing part resolved.
# Prints nothing (fails) if the part that doesn't exist yet contains "." or ".." segments.
canon_path() {
  local p="$1" d rest real
  case "$p" in /*) ;; *) p="${hook_cwd:-$PWD}/$p" ;; esac
  p="$(printf '%s' "$p" | sed 's#//*#/#g')"
  d="$p"; rest=""
  while [ ! -d "$d" ]; do
    rest="/$(basename "$d")$rest"; d="$(dirname "$d")"
  done
  real="$(cd -P "$d" 2>/dev/null && pwd)" || return 1
  case "$rest/" in */../*|*/./*) return 1 ;; esac
  # the existing part may itself have contained "..": cd -P resolved it
  printf '%s%s\n' "${real%/}" "$rest"
}

# Is the hook's working directory inside a repository that Keel is set up for?
in_keel_repo() {
  [ -n "${hook_cwd:-}" ] && [ -d "$hook_cwd" ] || return 1
  ( cd "$hook_cwd" 2>/dev/null && git rev-parse --git-dir >/dev/null 2>&1 \
    && [ -f "$(keel_store)/config.yaml" ] )
}

# Keel's read-only roles. They never touch the repository, but may write their own output (a spec, a plan,
# findings) into the Keel store, so the orchestrator doesn't have to retype it. keel-guard.sh enforces where.
is_keel_writer() {
  local r
  for r in planner plan-checker architect spec-reader researcher reviewer archivist bug-analyst; do
    case "$agent_type" in keel:"$r"|*:keel:"$r") return 0 ;; esac
    if [ "$agent_type" = "$r" ]; then in_keel_repo; return; fi
  done
  return 1
}

# Keel's own editing agents. Plugin agents are namespaced (keel:builder); a bare "builder" counts only
# inside a repository set up for Keel, so other projects' agents of the same name aren't affected.
is_keel_editor() {
  case "$agent_type" in
    keel:builder|keel:test-writer|*:keel:builder|*:keel:test-writer) return 0 ;;
    builder|test-writer) in_keel_repo ;;
    *) return 1 ;;
  esac
}
