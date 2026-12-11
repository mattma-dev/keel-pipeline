#!/usr/bin/env bash
# The feature branch: one feature (or bug fix) = one branch = one worktree = one PR.
#
#   keel-branch.sh name <feature>            print the feature branch (<branch_prefix>/<feature>)
#   keel-branch.sh detect                    print the feature checked out in the current directory, if any
#   keel-branch.sh commit <wt> <task-id> <title>
#                                            commit a verified task in its worktree as "<task-id>: <title>";
#                                            prints the commit. Exit 4 = nothing to commit.
#   keel-branch.sh refresh <wt>              bring the latest base branch into the feature branch: rebase
#                                            while the branch is unpushed, merge once it's on origin (so it
#                                            never needs a force-push). Exit 2 = conflict (aborted, files
#                                            printed): escalate.
#   keel-branch.sh base-ref                  print the ref to compare against: origin/<base> when it exists, else <base>
#   keel-branch.sh changed <wt>              list the uncommitted files in a worktree (what a commit would take)
#   keel-branch.sh commits <feature>         list the feature's commits on top of the base branch
#   keel-branch.sh push <feature>            push the feature branch to origin (never forced, never the base).
#                                            Refuses until the push is approved (state push=approved).
#   keel-branch.sh sync-base                 fast-forward the local base branch to origin/<base> (after merges
#                                            on GitHub), only if that's a plain fast-forward: uses the main
#                                            checkout when it's on the base branch (needs no conflicting local
#                                            edits), else updates the branch ref. Never creates a merge commit.
#
# Keel never merges into the base branch or pushes to it. A human merges the feature PR.
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

CONFLICT=2 NOTHING=4
root="$(keel_main_root)"
prefix="$(keel_cfg branch_prefix keel)"
base="$(keel_cfg base_branch main)"

fbranch() { printf '%s/%s\n' "$prefix" "$1"; }
base_ref() {
  if git -C "$root" rev-parse --verify --quiet "origin/$base" >/dev/null; then echo "origin/$base"; else echo "$base"; fi
}
need() { [ -n "${1:-}" ] || keel_die "$2"; }
is_dirty() { [ -n "$(git -C "$1" status --porcelain --untracked-files=normal)" ]; }

detect() {
  local b
  b="$(git symbolic-ref --quiet --short HEAD 2>/dev/null)" || exit 1
  case "$b" in
    "$prefix"/rescue/*) exit 1 ;;
    "$prefix"/*) printf '%s\n' "${b#"$prefix"/}" ;;
    *) exit 1 ;;
  esac
}

on_feature_branch() {   # refuse to commit or refresh anywhere but a Keel feature or slice branch
  local b
  b="$(git -C "$1" symbolic-ref --quiet --short HEAD)" || keel_die "$1 isn't on a branch (detached HEAD); check out the feature or slice branch first"
  case "$b" in
    "$prefix"/rescue/*) keel_die "$1 is on the rescue branch $b; check out the feature branch first" ;;
    "$prefix"/*) ;;
    *) keel_die "$1 is on $b, not a Keel branch" ;;
  esac
}

commit() {
  local wt="$1" id="$2" title="$3"
  [ -d "$wt" ] || keel_die "unknown worktree: $wt"
  # ids the stack cut can place: a task (t1, t3a), a slice fix (s2 review|ci|fix), or a feature fix
  printf '%s' "$id" | grep -Eq '^(t[0-9]+[a-z]?|s[0-9]+ (review|ci|fix)|review|ci|fix)$' \
    || keel_die "commit id '$id' isn't one Keel uses: t1, t3a, 's2 review', 's2 ci', 's2 fix', review, ci or fix (lowercase)"
  on_feature_branch "$wt"
  is_dirty "$wt" || { echo "keel: nothing to commit for $id in $wt" >&2; exit "$NOTHING"; }
  git -C "$wt" add -A
  git -C "$wt" commit --quiet -m "$id: $title"
  git -C "$wt" rev-parse HEAD
}

refresh() {
  local wt="$1" br onto
  [ -d "$wt" ] || keel_die "unknown worktree: $wt"
  is_dirty "$wt" && keel_die "$wt has uncommitted work; commit or rescue it before refreshing"
  on_feature_branch "$wt"
  br="$(git -C "$wt" symbolic-ref --quiet --short HEAD)" || keel_die "$wt isn't on a branch"
  git -C "$root" fetch --quiet origin "$base" 2>/dev/null || true
  onto="$(base_ref)"
  if git -C "$wt" merge-base --is-ancestor "$onto" HEAD; then
    echo "up to date with $onto"; git -C "$wt" rev-parse HEAD; return 0
  fi
  if git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$br" >/dev/null; then
    if git -C "$wt" merge --quiet --no-edit -m "Merge $onto into $br" "$onto" >/dev/null 2>&1; then
      echo "merged $onto into $br"
    else
      echo "conflict merging $onto into $br:" >&2
      git -C "$wt" diff --name-only --diff-filter=U >&2
      git -C "$wt" merge --abort
      exit "$CONFLICT"
    fi
  else
    if git -C "$wt" rebase --quiet "$onto" >/dev/null 2>&1; then
      echo "rebased $br onto $onto"
    else
      echo "conflict rebasing $br onto $onto:" >&2
      git -C "$wt" diff --name-only --diff-filter=U >&2
      git -C "$wt" rebase --abort
      exit "$CONFLICT"
    fi
  fi
  git -C "$wt" rev-parse HEAD
}

push() {
  local fb; fb="$(fbranch "$1")"
  [ "$(bash "$(dirname "$0")/keel-state.sh" get "$1" push)" = approved ] \
    || keel_die "push isn't approved for $1; approve it at the end of Review or run /k pr $1"
  [ "$fb" != "$base" ] || keel_die "refusing to push the base branch"
  git -C "$root" rev-parse --verify --quiet "refs/heads/$fb" >/dev/null || keel_die "no branch $fb"
  git -C "$root" push --quiet origin "refs/heads/$fb:refs/heads/$fb"   # explicit, so no push mapping can redirect it
  echo "pushed $fb"
}

sync_base() {
  local cur
  git -C "$root" fetch --quiet origin "$base" 2>/dev/null || keel_die "can't fetch origin/$base"
  git -C "$root" rev-parse --verify --quiet "origin/$base" >/dev/null || keel_die "no origin/$base"
  if [ "$(git -C "$root" rev-parse "$base")" = "$(git -C "$root" rev-parse "origin/$base")" ]; then
    echo "$base is already up to date"; return 0
  fi
  git -C "$root" merge-base --is-ancestor "$base" "origin/$base" \
    || keel_die "local $base has commits origin/$base doesn't (not a fast-forward); sync it yourself"
  cur="$(git -C "$root" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  if [ "$cur" = "$base" ]; then
    git -C "$root" merge --ff-only --quiet "origin/$base" \
      || keel_die "couldn't fast-forward $base in the main checkout (local edits in the way?)"
  else
    git -C "$root" fetch --quiet origin "$base:$base" || keel_die "couldn't update the $base ref"
  fi
  echo "$base fast-forwarded to $(git -C "$root" rev-parse --short "$base")"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  name)    need "${1:-}" "usage: name <feature>"; fbranch "$1" ;;
  detect)  detect ;;
  commit)  need "${3:-}" "usage: commit <wt> <task-id> <title>"; commit "$1" "$2" "$3" ;;
  refresh) need "${1:-}" "usage: refresh <wt>"; refresh "$1" ;;
  base-ref) git -C "$root" fetch --quiet origin "$base" 2>/dev/null || true; base_ref ;;
  changed) need "${1:-}" "usage: changed <wt>"; git -C "$1" status --porcelain --untracked-files=all ;;
  commits) need "${1:-}" "usage: commits <feature>"; git -C "$root" log --oneline --reverse "$(base_ref)..$(fbranch "$1")" ;;
  push)    need "${1:-}" "usage: push <feature>"; push "$1" ;;
  sync-base) sync_base ;;
  *) keel_die "usage: keel-branch.sh name|detect|commit|refresh|commits|push|sync-base ..." ;;
esac
