#!/usr/bin/env bash
# Reusable worktree pool, created on demand and stored outside the repository.
#
#   keel-pool.sh status
#   keel-pool.sh ensure <n>               create up to n worktrees (capped at pool_size)
#   keel-pool.sh lease <branch> [--from <ref>]
#                                         lease a worktree for a feature branch. If the branch already holds
#                                         a lease, that worktree is returned (resume). Otherwise a free, clean
#                                         worktree is leased: new branches start from <ref> (default: the base
#                                         branch), existing ones are checked out as they are. Prints the path.
#                                         Exit 75 = every worktree is busy: try again when one is released.
#   keel-pool.sh where <branch>           print the worktree leased for a branch (exit 1 if none)
#   keel-pool.sh touch <wt> [branch]      refresh a lease (before every agent and check); with a branch,
#                                         fail unless the worktree is still leased for it
#   keel-pool.sh release <wt> [--force]   free a worktree once its work is committed. Exit 3 = it has
#                                         uncommitted work; kept leased.
#   keel-pool.sh rebind <wt>              let the next agent edit a leased worktree (path guard)
#   keel-pool.sh parallel <wt> on|off     let several builders share the worktree for one task's independent
#                                         subtasks; each file belongs to the first builder that edits it.
#                                         "off" clears the claims and bindings.
#   keel-pool.sh rescue <wt>              commit uncommitted work to keel/rescue/<wt>-<time>, leaving it clean
#   keel-pool.sh reclaim                  free leases idle longer than lease_ttl_minutes if clean; report
#                                         idle ones that hold work
#   keel-pool.sh clean [--force]          remove the pool (refuses if any worktree has uncommitted work)
#
# A feature holds a worktree only while code is being written: commits live in the repo's shared .git,
# so once they're made the worktree can be released without losing anything.
# Safety rules (after Treehouse): a worktree with uncommitted or untracked changes is never handed out,
# reset or deleted without --force. Lease markers live in ~/.keel/repos/<id>/pool/, never in a worktree.
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

DEFER=75 DIRTY=3

root="$(keel_main_root)"
store="$(keel_store)"
wt_dir="$store/worktrees"
meta="$store/pool"
mkdir -p "$wt_dir" "$meta/agents"

pool_size="$(keel_cfg pool_size 2)"
base="$(keel_cfg base_branch main)"
warmup="$(keel_cfg warmup_cmd '')"
baseline="$(keel_cfg baseline_cmd '')"
project_dir="$(keel_cfg project_dir .)"
copy_ignored="$(keel_cfg copy_ignored local.properties)"
ttl_min="$(keel_cfg lease_ttl_minutes 120)"

base_ref() {
  if git -C "$root" rev-parse --verify --quiet "origin/$base" >/dev/null; then echo "origin/$base"; else echo "$base"; fi
}
fetch_base() { git -C "$root" fetch --quiet origin "$base" 2>/dev/null || true; }
count() { find "$wt_dir" -mindepth 1 -maxdepth 1 -type d -name 'wt-*' | wc -l | tr -d ' '; }
now() { date +%s; }
is_dirty() { [ -n "$(git -C "$1" status --porcelain --untracked-files=normal 2>/dev/null)" ]; }
is_leased() { [ -d "$meta/$1.lock" ]; }
# A lease without a timestamp is one being created right now: treat it as fresh, never as abandoned.
lease_age_min() { local t; t="$(cat "$meta/$1.lock/leased_at" 2>/dev/null || true)"; [ -n "$t" ] || t="$(now)"; echo $(( ($(now) - t) / 60 )); }
wt_name() { basename "$1"; }

clear_bindings() {   # drop agent -> worktree bindings for one worktree
  local f
  for f in "$meta"/agents/*; do
    [ -f "$f" ] || continue
    [ "$(cat "$f")" = "$1" ] && rm -f "$f"
  done
  rm -f "$meta/$1.lock/agent"
}

copy_files() {   # copy the git-ignored files the build needs (copy_ignored) from the main checkout
  local dir="$1" f
  for f in $copy_ignored; do
    [ -f "$root/$f" ] || continue
    if git -C "$dir" check-ignore -q "$f"; then
      mkdir -p "$(dirname "$dir/$f")"; cp "$root/$f" "$dir/$f"
    else
      echo "keel: $f isn't git-ignored in this repo; not copying it (it would make the worktree dirty)" >&2
    fi
  done
}

create_one() {   # create (or finish creating) wt-n; exit 2 if another session is creating it right now
  local n="$1" dir="$wt_dir/wt-$1"
  [ -f "$meta/wt-$n.ready" ] && return 0
  if [ ! -d "$dir" ]; then
    git -C "$root" worktree add --quiet --detach "$dir" "$(base_ref)" 2>/dev/null || return 2
  fi
  copy_files "$dir"
  if [ -n "$warmup" ] && [ "${KEEL_SKIP_WARMUP:-0}" != 1 ]; then
    (cd "$dir/$project_dir" && eval "$warmup") >"$meta/wt-$n.warmup.log" 2>&1 \
      || { echo "keel: warm-up failed for wt-$n, see $meta/wt-$n.warmup.log" >&2; return 1; }
  fi
  if [ -n "$baseline" ] && [ "${KEEL_SKIP_WARMUP:-0}" != 1 ]; then
    (cd "$dir/$project_dir" && eval "$baseline") >"$meta/wt-$n.baseline.log" 2>&1 \
      || { echo "keel: baseline check failed on $base for wt-$n; fix the base branch first" >&2; return 1; }
  fi
  touch "$meta/wt-$n.ready"
  echo "created wt-$n"
}

ensure() {
  local want="$1" n=1 made=0
  [ "$want" -gt "$pool_size" ] && want="$pool_size"
  fetch_base
  while [ "$n" -le "$want" ]; do
    if [ ! -d "$wt_dir/wt-$n" ]; then create_one "$n"; made=$((made+1)); fi
    n=$((n+1))
  done
  echo "pool: $(count)/$pool_size worktrees ($made new)"
}

reclaim() {   # free stale clean leases; never touch work
  local lock name dir age freed=0
  for lock in "$meta"/wt-*.lock; do
    [ -d "$lock" ] || continue
    name="$(basename "$lock" .lock)"; dir="$wt_dir/$name"
    age="$(lease_age_min "$name")"
    [ "$age" -ge "$ttl_min" ] || continue
    if [ -d "$dir" ] && is_dirty "$dir"; then
      echo "stale+dirty $name (leased ${age}m ago for $(cat "$lock/branch" 2>/dev/null)): run 'keel-pool.sh rescue $name'" >&2
    else
      [ -d "$dir" ] && git -C "$dir" checkout --quiet --detach 2>/dev/null || true
      clear_bindings "$name"; rm -rf "$lock"; freed=$((freed+1))
      echo "reclaimed $name (stale ${age}m, clean)" >&2
    fi
  done
  [ "${1:-}" = quiet ] || echo "reclaimed $freed"
}

leased_for() {   # the worktree name leased for a branch, if any
  local lock
  for lock in "$meta"/wt-*.lock; do
    [ -d "$lock" ] || continue
    [ "$(cat "$lock/branch" 2>/dev/null)" = "$1" ] && { basename "$lock" .lock; return 0; }
  done
  return 1
}

where() {
  local name; name="$(leased_for "${1:-}")" || exit 1
  printf '%s\n' "$wt_dir/$name"
}

touch_lease() {   # touch <wt> [branch]: refresh the lease, and with a branch, confirm it's still that feature's
  local name held; name="$(wt_name "${1:-}")"
  is_leased "$name" || keel_die "$name isn't leased any more; stop and lease again"
  if [ -n "${2:-}" ]; then
    held="$(cat "$meta/$name.lock/branch" 2>/dev/null || true)"
    [ "$held" = "$2" ] || keel_die "$name is leased for ${held:-nothing}, not $2; stop: another feature has it"
  fi
  now > "$meta/$name.lock/leased_at"
  echo "touched $name"
}

lease() {
  local branch="" from="" n=1 dir name co
  while [ $# -gt 0 ]; do
    case "$1" in
      --from) from="$2"; shift 2 ;;
      *) branch="$1"; shift ;;
    esac
  done
  [ -n "$branch" ] || keel_die "lease needs a branch name"
  [ -n "$from" ] || from="$(base_ref)"
  if name="$(leased_for "$branch")"; then   # this feature already holds a worktree: resume in it
    now > "$meta/$name.lock/leased_at"
    on_branch "$wt_dir/$name" "$branch"
    printf '%s\n' "$wt_dir/$name"
    return 0
  fi
  fetch_base
  reclaim quiet
  while [ "$n" -le "$pool_size" ]; do
    name="wt-$n"; dir="$wt_dir/$name"
    if [ ! -f "$meta/$name.ready" ] && ! is_leased "$name"; then
      create_one "$n" >&2 || { n=$((n+1)); continue; }   # failed or being created elsewhere: try the next
    fi
    if ! is_leased "$name" && mkdir "$meta/$name.lock" 2>/dev/null; then
      if is_dirty "$dir"; then   # never hand out or reset a worktree that holds work
        rmdir "$meta/$name.lock"
        echo "keel: $name has uncommitted work; skipping it (run 'keel-pool.sh rescue $name')" >&2
        n=$((n+1)); continue
      fi
      if git -C "$root" worktree list --porcelain | grep -qx "branch refs/heads/$branch"; then
        rm -rf "$meta/$name.lock"
        keel_die "$branch is checked out in another worktree (often the main checkout or Android Studio); switch that checkout to another branch, or detach it with 'git checkout --detach', then retry"
      fi
      printf '%s\n' "$branch" > "$meta/$name.lock/branch"
      now > "$meta/$name.lock/leased_at"
      if git -C "$root" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
        co=(checkout --quiet "$branch")
      else
        co=(checkout --quiet --no-track -b "$branch" "$from")   # no upstream: a bare push can't reach the base
      fi
      if ! git -C "$dir" "${co[@]}"; then   # never leak the slot on a failed checkout
        rm -rf "$meta/$name.lock"
        keel_die "could not check out $branch in $name"
      fi
      copy_files "$dir"   # pick up changes since the worktree was created (a new google-services.json…)
      git -C "$dir" rev-parse HEAD > "$meta/$name.lock/start_sha"
      printf '%s\n' "$dir"
      return 0
    fi
    n=$((n+1))
  done
  echo "deferred: all $pool_size worktrees are busy ($(busy_list)); retry when one is released, or raise pool_size" >&2
  exit "$DEFER"
}

on_branch() {   # make sure a resumed worktree is on its feature branch (or one of its slice branches)
  local dir="$1" branch="$2" cur
  cur="$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  case "$cur" in "$branch"|"$branch"--s*) return 0 ;; esac
  if is_dirty "$dir"; then
    keel_die "$(wt_name "$dir") is leased for $branch but is on ${cur:-a detached HEAD} with uncommitted work; rescue it first"
  fi
  git -C "$dir" checkout --quiet "$branch" || keel_die "could not switch $(wt_name "$dir") back to $branch"
  echo "keel: $(wt_name "$dir") was on ${cur:-a detached HEAD}; switched back to $branch" >&2
}

busy_list() {
  local lock out=""
  for lock in "$meta"/wt-*.lock; do
    [ -d "$lock" ] || continue
    out="$out${out:+, }$(basename "$lock" .lock)=$(cat "$lock/branch" 2>/dev/null)"
  done
  printf '%s' "$out"
}

release() {
  local name force="${2:-}"
  name="$(wt_name "${1:-}")"
  [ -d "$wt_dir/$name" ] || keel_die "unknown worktree: ${1:-}"
  if is_dirty "$wt_dir/$name" && [ "$force" != "--force" ]; then
    echo "keel: $name has uncommitted work; kept leased. Commit it, run 'keel-pool.sh rescue $name', or release --force to discard." >&2
    exit "$DIRTY"
  fi
  if [ "$force" = "--force" ]; then
    git -C "$wt_dir/$name" reset --quiet --hard
    git -C "$wt_dir/$name" clean --quiet -fd
  fi
  git -C "$wt_dir/$name" checkout --quiet --detach
  clear_bindings "$name"
  rm -rf "$meta/$name.lock"
  echo "released $name"
}

rebind() {
  local name; name="$(wt_name "${1:-}")"
  is_leased "$name" || keel_die "$name isn't leased"
  clear_bindings "$name"
  echo "rebind $name: the next agent to edit it will be bound"
}

parallel() {
  local name; name="$(wt_name "${1:-}")"
  is_leased "$name" || keel_die "$name isn't leased"
  case "${2:-}" in
    on)  clear_bindings "$name"; rm -rf "$meta/$name.lock/claims"; touch "$meta/$name.lock/parallel"
         echo "parallel $name: on (each file belongs to the first builder that edits it)" ;;
    off) rm -f "$meta/$name.lock/parallel"; rm -rf "$meta/$name.lock/claims"; clear_bindings "$name"
         echo "parallel $name: off" ;;
    *) keel_die "usage: parallel <wt> on|off" ;;
  esac
}

rescue() {
  local name dir rb
  name="$(wt_name "${1:-}")"; dir="$wt_dir/$name"
  [ -d "$dir" ] || keel_die "unknown worktree: ${1:-}"
  is_dirty "$dir" || { echo "$name is clean; nothing to rescue"; return 0; }
  local back
  back="$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  rb="keel/rescue/$name-$(date +%Y%m%d-%H%M%S)"
  git -C "$dir" checkout --quiet -b "$rb"
  git -C "$dir" add -A
  git -C "$dir" -c user.name="${GIT_AUTHOR_NAME:-keel}" -c user.email="${GIT_AUTHOR_EMAIL:-keel@localhost}" \
    commit --quiet --no-verify -m "rescue: uncommitted work from $name"
  # Go back to where the work came from, so the next commit doesn't land on the rescue branch.
  if [ -n "$back" ]; then git -C "$dir" checkout --quiet "$back"; else git -C "$dir" checkout --quiet --detach "$rb~1"; fi
  echo "rescued $name to branch $rb (worktree back on ${back:-a detached HEAD})"
}

status() {
  local d name state
  echo "pool_size=$pool_size base=$base lease_ttl=${ttl_min}m store=$store"
  for d in "$wt_dir"/wt-*; do
    [ -d "$d" ] || continue
    name="$(wt_name "$d")"
    if is_leased "$name"; then
      state="leased:$(cat "$meta/$name.lock/branch" 2>/dev/null) age=$(lease_age_min "$name")m"
      [ -f "$meta/$name.lock/agent" ] && state="$state agent=$(cat "$meta/$name.lock/agent")"
      [ "$(lease_age_min "$name")" -ge "$ttl_min" ] && state="$state STALE"
    elif [ -f "$meta/$name.ready" ]; then state="free"
    else state="not-ready"; fi
    is_dirty "$d" && state="$state DIRTY"
    echo "$name $state"
  done
}

clean() {
  local d lock
  if [ "${1:-}" != "--force" ]; then
    for lock in "$meta"/wt-*.lock; do
      [ -d "$lock" ] && keel_die "$(basename "$lock" .lock) is leased for $(cat "$lock/branch" 2>/dev/null); release it first or use clean --force"
    done
    for d in "$wt_dir"/wt-*; do
      [ -d "$d" ] || continue
      is_dirty "$d" && keel_die "$(wt_name "$d") has uncommitted work; rescue it or use clean --force"
    done
  fi
  for d in "$wt_dir"/wt-*; do
    [ -d "$d" ] || continue
    git -C "$root" worktree remove --force "$d"
  done
  git -C "$root" worktree prune
  rm -rf "${meta:?}"/wt-* "${meta:?}"/agents/*
  echo "pool removed"
}

cmd="${1:-status}"; shift || true
case "$cmd" in
  status)  status ;;
  ensure)  ensure "${1:-1}" ;;
  where)   where "${1:-}" ;;
  touch)   touch_lease "${1:-}" "${2:-}" ;;
  lease)   lease "$@" ;;
  release) release "${1:-}" "${2:-}" ;;
  rebind)  rebind "${1:-}" ;;
  parallel) parallel "${1:-}" "${2:-}" ;;
  rescue)  rescue "${1:-}" ;;
  reclaim) reclaim ;;
  clean)   clean "${1:-}" ;;
  *) keel_die "unknown command: $cmd" ;;
esac
