#!/usr/bin/env bash
# Wait for the CI run of a pull request's current head commit and print one verdict, with no model involved.
#
#   keel-ci-wait.sh <pr> [--timeout-min N] [--record <feature> <key>]
#
#   Waits (polling quietly) until the checks for the PR's head commit finish, then prints exactly one of:
#     PASS             every run succeeded (or was skipped)
#     FAIL             with the failing job and step, and the last ~60 lines of the failed log
#     NO CI            no workflow ran for that commit (the branch has none, or it doesn't trigger on PRs)
#     STILL RUNNING    the time budget (default 25 minutes) ran out
#   Exit 0, 1, 2, 3 respectively. --record stores the result as ci.<key> in the feature's state
#   (pass | fail | none), for implement/implementation-state.md.
#   KEEL_CI_POLL (seconds between polls, default 30) and KEEL_CI_GRACE (seconds to wait for a run to
#   appear, default 120) can be lowered. Run it with the Bash tool's background option and act once.
set -uo pipefail
. "$(dirname "$0")/keel-lib.sh"

pr="${1:-}"; [ -n "$pr" ] || keel_die "usage: keel-ci-wait.sh <pr> [--timeout-min N] [--record <feature> <key>]"
shift; timeout_min=25; feature=""; key=""
while [ $# -gt 0 ]; do
  case "$1" in
    --timeout-min) timeout_min="${2:-25}"; shift 2 ;;
    --record) feature="${2:-}"; key="${3:-}"; [ -n "$feature" ] && [ -n "$key" ] || keel_die "--record needs <feature> <key>"; shift 3 ;;
    *) keel_die "unknown option: $1" ;;
  esac
done
poll="${KEEL_CI_POLL:-30}"; grace="${KEEL_CI_GRACE:-120}"
r="$(git -C "$(keel_main_root)" remote get-url origin 2>/dev/null | sed -E 's#^(https?://[^/]+/|ssh://[^/]+/|[^@]+@[^:]+:)##; s#\.git$##')"
[ -n "$r" ] || keel_die "no origin remote"

finish() {   # finish <word> <exit> <state value>
  printf '%s\n' "$1"; [ -z "$4" ] || printf '%s\n' "$4"
  if [ -n "$feature" ]; then bash "$(dirname "$0")/keel-state.sh" set "$feature" "ci.$key" "$3" >/dev/null 2>&1 || true; fi
  exit "$2"
}

start="$(date +%s)"; deadline=$(( start + timeout_min * 60 ))
while :; do
  sha="$(gh api "repos/$r/pulls/$pr" --jq .head.sha 2>/dev/null)"
  [ -n "$sha" ] || keel_die "can't read PR #$pr (gh not authenticated, or no such PR)"
  runs="$(gh api "repos/$r/actions/runs?head_sha=$sha" --jq '.workflow_runs[] | "\(.id) \(.status) \(.conclusion)"' 2>/dev/null)"
  if [ -z "$runs" ]; then
    [ $(( $(date +%s) - start )) -lt "$grace" ] || finish "NO CI" 2 none ""
  elif printf '%s\n' "$runs" | grep -Eq ' (queued|in_progress|waiting|requested|pending) '; then
    :
  else
    live="$(printf '%s\n' "$runs" | grep -v ' cancelled$' || true)"
    if [ -z "$live" ]; then :   # only cancelled runs: a newer push superseded them; keep waiting for the new one
    elif printf '%s\n' "$live" | grep -Eq ' (failure|timed_out|startup_failure|action_required)$'; then
      id="$(printf '%s\n' "$live" | grep -E ' (failure|timed_out|startup_failure|action_required)$' | head -1 | cut -d' ' -f1)"
      jobs="$(gh api "repos/$r/actions/runs/$id/jobs" --jq '.jobs[] | select(.conclusion=="failure") | "\(.name): \([.steps[] | select(.conclusion=="failure") | .name] | join(", "))"' 2>/dev/null)"
      excerpt="$(gh run view "$id" --log-failed 2>&1 | tail -60)"
      finish "FAIL" 1 fail "Run $id on ${sha:0:9}. Failed: ${jobs:-unknown job}
$excerpt"
    else
      finish "PASS" 0 pass "Run(s) on ${sha:0:9}: $(printf '%s\n' "$live" | wc -l | tr -d ' ') succeeded"
    fi
  fi
  [ "$(date +%s)" -lt "$deadline" ] || finish "STILL RUNNING" 3 running "PR #$pr at ${sha:0:9}; run this again"
  sleep "$poll"
done
