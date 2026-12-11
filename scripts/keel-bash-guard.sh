#!/usr/bin/env bash
# shellcheck disable=SC2034  # input and agent_type are read by keel-hooklib.sh
# PreToolUse guard for Bash. Backs Keel's rules where permission rules can't (they match command
# prefixes, so `git -C <dir> push` slips past a `git push` deny rule):
#
#   1. In a repository set up for Keel, nobody pushes with git directly, from any session or agent.
#      Pushes go through keel-branch.sh / keel-stack.sh push, which refuse until you've approved.
#      `gh pr merge` is refused too: merging is yours.
#   2. Keel's builder and test-writer agents don't move branches or history: no git commit, checkout,
#      switch, stash, reset, rebase, merge, branch, restore, clean, cherry-pick, tag or worktree.
#      Keel commits a task itself, after its checks pass.
#   3. Keel's read-only roles (researcher, planner, reviewer, ...) use Bash only for read-only git.
#   4. A builder in parallel subtask mode writes files only with the Edit and Write tools, where the
#      path guard gives each file to one builder: shell writes (sed -i, redirects, tee, cp, mv, rm) and
#      Gradle runs are refused.
#
# Exit 2 blocks the command with the reason; anything else passes untouched.
set -u
KEEL_HOME="${KEEL_HOME:-$HOME/.keel}"
input="$(cat)"
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/keel-lib.sh"
. "$here/keel-hooklib.sh"
hook_cwd="$(json_field cwd)"
cmd="$(json_field command)"
[ -n "$cmd" ] || exit 0
agent_id="$(json_field agent_id)"
agent_type="$(json_field agent_type)"

block() { echo "keel guard: $*" >&2; exit 2; }
has() { printf '%s\n' "$cmd" | grep -Eq "$1"; }

# git, then any global options (-C <dir>, -c <k=v>, --git-dir=…, --no-pager…), then the subcommand
G='(^|[^[:alnum:]_./-])git([[:space:]]+(-[Cc][[:space:]]+[^[:space:]]+|--[a-z-]+(=[^[:space:]]+)?|-[a-z]))*[[:space:]]+'

editor=0; is_keel_editor && editor=1
repo=0; in_keel_repo && repo=1
case "$agent_type" in keel:*|*:keel:*) keel_agent=1 ;; *) keel_agent=0 ;; esac
[ "$editor" = 1 ] || [ "$repo" = 1 ] || [ "$keel_agent" = 1 ] || exit 0

# `allow_git_push: true` in the repo's config.yaml lifts this for the main session; Keel's own agents
# (builder, reviewer, ...) are always refused, and keel-branch.sh / keel-stack.sh still wait for approval.
allow_push=0
if [ "$keel_agent" = 0 ] && [ -n "${hook_cwd:-}" ] \
  && [ "$(cd "$hook_cwd" 2>/dev/null && keel_cfg allow_git_push false)" = true ]; then allow_push=1; fi
if [ "$allow_push" = 0 ] && has "${G}push([[:space:]]|\$)"; then
  block "no direct git push in a Keel repository. Keel pushes with keel-branch.sh / keel-stack.sh push after you approve (/k pr <feature>); or push yourself in a terminal; or set allow_git_push: true in this repo's Keel config.yaml."
fi
if has '(^|[^[:alnum:]_-])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)'; then
  block "Keel never merges PRs; merging is yours."
fi

# Read-only roles: Bash only for read-only git (to read code at a branch, not the disk checkout).
case "$agent_type" in
  *researcher|*planner|*plan-checker|*architect|*module-mapper|*reviewer|*archivist|*context-loader|*bug-analyst)
    case "$agent_type" in keel:*|*:keel:*) ro=1 ;; *) ro=0; [ "$repo" = 1 ] && ro=1 ;; esac
    if [ "$ro" = 1 ]; then
      parts="$(printf '%s\n' "$cmd" | sed -E 's/(&&|\|\||;|\|)/\n/g')"
      while IFS= read -r part; do
        part="$(printf '%s' "$part" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]*2>(&1|\/dev\/null)//g')"
        [ -n "$part" ] || continue
        case "$part" in
          cd\ *|head\ *|head|tail\ *|wc\ *|sort|sort\ *|uniq|uniq\ *|cut\ *) continue ;;
        esac
        if printf '%s' "$part" | grep -Eq '^git([[:space:]]+(-C[[:space:]]+[^[:space:]]+|--no-pager))*[[:space:]]+(show|grep|log|diff|ls-files|ls-tree|rev-parse|status|cat-file|blame|merge-base|rev-list|for-each-ref)([[:space:]]|$)' \
           && ! printf '%s' "$part" | grep -Eq '(>|--output)'; then
          continue
        fi
        block "$agent_type uses Bash only for read-only git (show, grep, log, diff, ...); refused: $part"
      done <<PARTS
$parts
PARTS
    fi
    exit 0 ;;
esac

[ "$editor" = 1 ] || exit 0

if has "${G}(commit|checkout|switch|stash|reset|rebase|merge|branch|restore|clean|cherry-pick|am|tag|worktree|update-ref)([[:space:]]|\$)"; then
  block "$agent_type doesn't change branches or history. Leave your changes uncommitted; Keel commits the task after its checks pass. Read-only git (status, diff, log, show) is fine."
fi

# Parallel subtask mode: find the worktree this agent is bound to, or that the command works in.
wt=""
if [ -n "$agent_id" ]; then
  for b in "$KEEL_HOME"/repos/*/pool/agents/"$agent_id"; do [ -f "$b" ] && wt="$(cat "$b")" && meta="$(dirname "$(dirname "$b")")"; done
fi
if [ -z "$wt" ]; then
  wt="$(printf '%s\n' "$cmd $hook_cwd" | grep -oE '/worktrees/wt-[0-9]+' | head -1 | sed 's#.*/##')"
  for m in "$KEEL_HOME"/repos/*/pool; do [ -n "$wt" ] && [ -d "$m/$wt.lock" ] && meta="$m"; done
fi
if [ -n "$wt" ] && [ -n "${meta:-}" ] && [ -f "$meta/$wt.lock/parallel" ]; then
  writes=0
  has '(sed|perl)[[:space:]]+(-[a-zA-Z]*i|-pi)' && writes=1
  has '(^|[^[:alnum:]_-])(tee|cp|mv|rm|install|truncate)[[:space:]]' && writes=1
  # a redirect to a file (not to /dev/null, not 2>&1)
  printf '%s\n' "$cmd" | sed -E 's#[0-9]*>>?[[:space:]]*/dev/null##g; s#[0-9]*>&[0-9]##g' | grep -Eq '>' && writes=1
  has '(^|[^[:alnum:]_-])(\./gradlew|gradle)([[:space:]]|$)' && writes=1
  if [ "$writes" = 1 ]; then
    block "parallel subtask mode: change files only with the Edit and Write tools (each file belongs to one builder), and don't run Gradle; the task is checked as a whole after all builders finish."
  fi
fi
exit 0
