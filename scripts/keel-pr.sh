#!/usr/bin/env bash
# Pull request edits through the REST API. `gh pr edit` fails on repositories that still have classic
# Projects ("Projects (classic) is being deprecated" GraphQL error), so Keel uses `gh api` for these.
#
#   keel-pr.sh edit-body <pr> <file>   replace the PR description with the file's contents
#   keel-pr.sh set-base <pr> <branch>  retarget the PR (e.g. the next stacked PR, once the one below merged)
#   keel-pr.sh state <pr>              print: <number> state=<open|closed> merged=<true|false> base=<branch> draft=<true|false>
#   keel-pr.sh ready <pr>              mark a draft PR ready for review (GraphQL, via gh pr ready)
#
# Reading and editing only: Keel never merges (`gh pr merge` is refused by the Bash guard).
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"

repo() {
  git -C "$(keel_main_root)" remote get-url origin 2>/dev/null \
    | sed -E 's#^(https?://[^/]+/|ssh://[^/]+/|[^@]+@[^:]+:)##; s#\.git$##'
}
need() { [ -n "${1:-}" ] || keel_die "$2"; }
r="$(repo)"; [ -n "$r" ] || keel_die "no origin remote"

cmd="${1:-}"; shift || true
case "$cmd" in
  edit-body) need "${2:-}" "usage: edit-body <pr> <file>"; [ -f "$2" ] || keel_die "no such file: $2"
    gh api -X PATCH "repos/$r/pulls/$1" -F "body=@$2" --jq '"PR #\(.number) description updated"' ;;
  set-base)  need "${2:-}" "usage: set-base <pr> <branch>"
    gh api -X PATCH "repos/$r/pulls/$1" -f "base=$2" --jq '"PR #\(.number) now targets \(.base.ref)"' ;;
  state)     need "${1:-}" "usage: state <pr>"
    gh api "repos/$r/pulls/$1" --jq '"#\(.number) state=\(.state) merged=\(.merged) base=\(.base.ref) draft=\(.draft)"' ;;
  ready)     need "${1:-}" "usage: ready <pr>"; gh pr ready "$1" ;;
  *) keel_die "usage: keel-pr.sh edit-body|set-base|state|ready ..." ;;
esac
