#!/usr/bin/env bash
# Stacked PRs: a large feature is built on one branch, then cut into slices, each its own small PR.
# Slice k's branch is <prefix>/<feature>--s<k>; its PR targets slice k-1's branch (slice 1 targets the
# base). The slices are pointers into the feature branch's history, so nothing is built twice.
#
#   keel-stack.sh plan <feature> "s1:t1,t2 s2:t3 s3:t4,t5"   record which tasks make up each slice
#   keel-stack.sh cut <feature>          create or move each slice branch to the last commit of its slice.
#                                        Every commit's subject must start with a task id ("t3: …") or a
#                                        slice id ("s2 review: …"), in slice order. Exit 2 = out of order.
#   keel-stack.sh list <feature>         slice, branch, tip, merged, PR
#   keel-stack.sh branch <feature> <sK>  print a slice's branch name
#   keel-stack.sh set-pr <feature> <sK> <number>
#   keel-stack.sh mark-merged <feature> <sK>
#   keel-stack.sh restack <feature> <wt> rebase every unmerged slice onto the one below it (the lowest
#                                        onto the latest base), dropping merged slices and carrying fixes
#                                        made on any slice up the stack. <wt> is a leased, clean worktree.
#                                        Exit 2 = conflict (aborted).
#   keel-stack.sh needs-restack <feature>  after a slice merged: exit 0 (prints yes) when the remaining slices
#                                        must be rebased, exit 1 (prints no) when every merged slice's tip is
#                                        already in the base (a merge-commit merge): then the next PR only
#                                        needs its base retargeted (keel-pr.sh set-base), with no rewrite,
#                                        no push and no new CI run. Squash and rebase merges say yes.
#   keel-stack.sh push <feature>         push every unmerged slice branch. Needs push approval. A branch
#                                        rewritten by a restack is pushed with --force-with-lease; this is
#                                        the only forced push Keel makes, and only on its own slice branches.
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

CONFLICT=2
here="$(dirname "$0")"
root="$(keel_main_root)"
prefix="$(keel_cfg branch_prefix keel)"
base="$(keel_cfg base_branch main)"
st() { bash "$here/keel-state.sh" "$@"; }
fb() { printf '%s/%s\n' "$prefix" "$1"; }
sb() { printf '%s/%s--%s\n' "$prefix" "$1" "$2"; }
base_ref() {
  if git -C "$root" rev-parse --verify --quiet "origin/$base" >/dev/null; then echo "origin/$base"; else echo "$base"; fi
}
slices() { st get "$1" slices | tr ' ' '\n' | sed -n 's/^\(s[0-9]*\):.*/\1/p'; }
slice_of_task() { st get "$1" slices | tr ' ' '\n' | awk -F: -v t="$2" '{n=split($2,a,","); for(i=1;i<=n;i++) if(a[i]==t) print $1}'; }
need_slices() { [ -n "$(st get "$1" slices)" ] || keel_die "feature $1 has no slices (single PR)"; }

plan_stack() {
  printf '%s' "$2" | grep -Eq '^s[0-9]+:[a-z0-9,]+( s[0-9]+:[a-z0-9,]+)*$' || keel_die "slices look like: \"s1:t1,t2 s2:t3\""
  st set "$1" slices "$2"; echo "slices for $1: $2"
}

cut_stack() {   # not "cut": that would shadow the cut command used below
  local f="$1" b order="" cur="" n=0 sha subj s idx prev_idx=0 last
  need_slices "$f"
  git -C "$root" fetch --quiet origin "$base" 2>/dev/null || true
  b="$(git -C "$root" merge-base "$(base_ref)" "$(fb "$f")")"
  for s in $(slices "$f"); do order="$order $s"; done
  while read -r sha subj; do
    [ -n "$sha" ] || continue
    case "$subj" in
      s[0-9]*\ *) s="${subj%% *}" ;;
      t[0-9]*:*) s="$(slice_of_task "$f" "${subj%%:*}")" ;;
      *) s="" ;;
    esac
    [ -n "$s" ] || { echo "keel: commit ${sha:0:9} \"$subj\" doesn't name a task or slice in the plan" >&2; exit "$CONFLICT"; }
    idx=0; n=0; for cur in $order; do n=$((n+1)); [ "$cur" = "$s" ] && idx=$n; done
    [ "$idx" -gt 0 ] || { echo "keel: commit ${sha:0:9} names unknown slice $s" >&2; exit "$CONFLICT"; }
    [ "$idx" -ge "$prev_idx" ] || { echo "keel: commit ${sha:0:9} \"$subj\" (slice $s) comes after a later slice; slices must be in order" >&2; exit "$CONFLICT"; }
    prev_idx="$idx"
    st set "$f" "slice.$s.tip" "$sha"
  done <<EOF
$(git -C "$root" log --reverse --format='%H %s' "$b..$(fb "$f")")
EOF
  st set "$f" stack.base "$b"
  for s in $order; do
    last="$(st get "$f" "slice.$s.tip")"
    [ -n "$last" ] || keel_die "slice $s has no commits"
    git -C "$root" branch --quiet -f "$(sb "$f" "$s")" "$last"
    printf '%s %s %s\n' "$s" "$(sb "$f" "$s")" "${last:0:9}"
  done
}

list_stack() {
  local f="$1" s
  need_slices "$f"
  for s in $(slices "$f"); do
    printf '%s %s tip=%s merged=%s pr=%s\n' "$s" "$(sb "$f" "$s")" "$(st get "$f" "slice.$s.tip" | cut -c1-9)" \
      "$(st get "$f" "slice.$s.merged")" "$(st get "$f" "slice.$s.pr")"
  done
}

checked_out_elsewhere() {   # print the branches among the arguments that some worktree has checked out
  git -C "$root" worktree list --porcelain | sed -n 's#^branch refs/heads/##p' | while read -r b; do
    for x in "$@"; do if [ "$b" = "$x" ]; then echo "$b"; fi; done
  done
  return 0
}

drop_tmp() {
  git -C "$root" for-each-ref --format='%(refname:short)' "refs/heads/keel-tmp/$1--*" | while read -r t; do
    git -C "$root" branch --quiet -D "$t"
  done
  return 0
}

# All-or-nothing: slices are rebased on temporary branches; real branches and state change only once
# every slice has been rebased. A conflict leaves everything exactly as it was.
restack_stack() {
  local f="$1" wt="$2" onto old s br tmp new top="" plan="" busy all
  need_slices "$f"
  [ -d "$wt" ] || keel_die "unknown worktree: $wt"
  [ -z "$(git -C "$wt" status --porcelain --untracked-files=normal)" ] || keel_die "$wt has uncommitted work"
  local last_slice; last_slice="$(slices "$f" | tail -1)"
  git -C "$root" merge-base --is-ancestor "$(fb "$f")" "$(sb "$f" "$last_slice")" \
    || keel_die "$(fb "$f") has commits that aren't on any slice branch; commit fixes on a slice branch, or run cut again before anything is pushed"
  git -C "$wt" checkout --quiet --detach
  all="$(fb "$f")"; for s in $(slices "$f"); do all="$all $(sb "$f" "$s")"; done
  # shellcheck disable=SC2086  # all is a list of branch names
  busy="$(checked_out_elsewhere $all)"
  [ -z "$busy" ] || keel_die "checked out in a worktree, so it can't be moved: $busy (switch that checkout to another branch or detach it)"
  git -C "$root" fetch --quiet origin "$base" 2>/dev/null || true
  onto="$(git -C "$root" rev-parse "$(base_ref)")"
  old="$(st get "$f" stack.base)"
  drop_tmp "$f"
  for s in $(slices "$f"); do
    if [ "$(st get "$f" "slice.$s.merged")" = yes ]; then
      old="$(st get "$f" "slice.$s.tip")"; continue
    fi
    br="$(sb "$f" "$s")"; tmp="keel-tmp/$f--$s"
    git -C "$root" branch --quiet -f "$tmp" "$br"
    if ! git -C "$wt" rebase --quiet --onto "$onto" "$old" "$tmp" >/dev/null 2>&1; then
      echo "conflict restacking $br (nothing was changed):" >&2
      git -C "$wt" diff --name-only --diff-filter=U >&2
      git -C "$wt" rebase --abort
      git -C "$wt" checkout --quiet --detach
      drop_tmp "$f"
      exit "$CONFLICT"
    fi
    git -C "$wt" checkout --quiet --detach
    new="$(git -C "$root" rev-parse "$tmp")"
    old="$(st get "$f" "slice.$s.tip")"     # the next slice was built on this slice's old tip
    plan="$plan $s:$new"; onto="$new"; top="$new"
  done
  for s in $plan; do   # every slice rebased: now commit the result
    git -C "$root" branch --quiet -f "$(sb "$f" "${s%%:*}")" "${s#*:}"
    st set "$f" "slice.${s%%:*}.tip" "${s#*:}"
    echo "restacked ${s%%:*} at $(printf '%s' "${s#*:}" | cut -c1-9)"
  done
  drop_tmp "$f"
  st set "$f" stack.base "$(git -C "$root" rev-parse "$(base_ref)")"
  if [ -n "$top" ]; then git -C "$root" branch --quiet -f "$(fb "$f")" "$top"; fi
}

# Never overwrites work Keel didn't push: the lease is the commit Keel itself last pushed, and a remote
# branch that moved since (a reviewer's suggestion, someone else's commit) stops the push.
push_stack() {
  local f="$1" s br remote pushed local_sha ref
  need_slices "$f"
  [ "$(st get "$f" push)" = approved ] || keel_die "push isn't approved for $f; approve it at the end of Review or run /k pr $f"
  for s in $(slices "$f"); do   # check every slice before pushing any
    [ "$(st get "$f" "slice.$s.merged")" = yes ] && continue
    br="$(sb "$f" "$s")"; ref="refs/heads/$br"
    remote="$(git -C "$root" ls-remote origin "$ref" | cut -f1)"
    pushed="$(st get "$f" "slice.$s.pushed")"
    [ -n "$remote" ] || continue
    git -C "$root" fetch --quiet origin "+$ref:refs/remotes/origin/$br"
    if [ "$remote" != "$pushed" ] && ! git -C "$root" merge-base --is-ancestor "$remote" "$br"; then
      echo "keel: origin/$br has commits Keel didn't push; refusing to overwrite them:" >&2
      git -C "$root" log --oneline "${pushed:-$br}..$remote" >&2 || true
      echo "Bring them into the slice first (cherry-pick onto $br, then restack), or confirm they can be dropped." >&2
      exit "$CONFLICT"
    fi
  done
  for s in $(slices "$f"); do
    [ "$(st get "$f" "slice.$s.merged")" = yes ] && continue
    br="$(sb "$f" "$s")"; ref="refs/heads/$br"
    remote="$(git -C "$root" ls-remote origin "$ref" | cut -f1)"
    local_sha="$(git -C "$root" rev-parse "$br")"
    if [ -z "$remote" ]; then
      git -C "$root" push --quiet origin "$ref:$ref"; echo "pushed $br"
    elif [ "$remote" = "$local_sha" ]; then
      echo "up to date $br"
    elif git -C "$root" merge-base --is-ancestor "$remote" "$br"; then
      git -C "$root" push --quiet origin "$ref:$ref"; echo "pushed $br"
    else
      git -C "$root" push --quiet --force-with-lease="$ref:$remote" origin "$ref:$ref"; echo "pushed $br (restacked, with lease)"
    fi
    st set "$f" "slice.$s.pushed" "$local_sha"
  done
}

needs_restack() {
  local f="$1" s br ref; need_slices "$f"
  git -C "$root" fetch --quiet origin "$base" 2>/dev/null || true
  ref="$(base_ref)"
  for s in $(slices "$f"); do
    [ "$(st get "$f" "slice.$s.merged")" = yes ] || continue
    br="$(sb "$f" "$s")"
    git -C "$root" rev-parse --verify --quiet "refs/heads/$br" >/dev/null || continue
    if ! git -C "$root" merge-base --is-ancestor "$br" "$ref"; then echo yes; return 0; fi
  done
  echo no; return 1
}

cmd="${1:-}"; shift || true
case "$cmd" in
  plan)        [ $# -eq 2 ] || keel_die "usage: plan <feature> \"s1:t1,t2 s2:t3\""; plan_stack "$1" "$2" ;;
  cut)         [ $# -eq 1 ] || keel_die "usage: cut <feature>"; cut_stack "$1" ;;
  list)        [ $# -eq 1 ] || keel_die "usage: list <feature>"; list_stack "$1" ;;
  branch)      [ $# -eq 2 ] || keel_die "usage: branch <feature> <sK>"; sb "$1" "$2" ;;
  set-pr)      [ $# -eq 3 ] || keel_die "usage: set-pr <feature> <sK> <number>"; st set "$1" "slice.$2.pr" "$3"; echo "$2 → PR $3" ;;
  mark-merged) [ $# -eq 2 ] || keel_die "usage: mark-merged <feature> <sK>"; st set "$1" "slice.$2.merged" yes; echo "$2 merged" ;;
  restack)     [ $# -eq 2 ] || keel_die "usage: restack <feature> <wt>"; restack_stack "$1" "$2" ;;
  push)        [ $# -eq 1 ] || keel_die "usage: push <feature>"; push_stack "$1" ;;
  needs-restack) [ $# -eq 1 ] || keel_die "usage: needs-restack <feature>"; needs_restack "$1" ;;
  *) keel_die "usage: keel-stack.sh plan|cut|list|branch|set-pr|mark-merged|restack|needs-restack|push ..." ;;
esac
