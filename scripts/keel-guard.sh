#!/usr/bin/env bash
# shellcheck disable=SC2034  # input and hook_cwd are read by keel-hooklib.sh
# PreToolUse guard for Edit, Write, MultiEdit and NotebookEdit. Makes worktree isolation a guarantee:
#
#   1. Keel's builder and test-writer agents may edit only inside a Keel pool worktree.
#   2. Nobody edits a pool worktree that isn't leased.
#   3. A leased worktree is bound to the first agent that edits it; other agents are refused
#      until the orchestrator runs `keel-pool.sh rebind <wt>` (or the lease is released).
#   4. An agent bound to one worktree can't edit another.
#   5. Keel's read-only roles (planner, reviewer, spec-reader, ...) may Write only into the Keel store:
#      features/<feature>/ (never the state file) and context/. Nothing in the repository, nothing else.
#   6. Parallel mode (`keel-pool.sh parallel <wt> on`): several builders share the worktree for one task's
#      independent subtasks. Each file belongs to the first builder that edits it; another builder editing
#      that file is refused, so parallel builders can't overwrite each other.
#
# Paths are made canonical first (no "..", no "//", symlinks resolved), so they can't sneak past these rules.
# Anything unrelated to Keel passes through untouched (exit 0, no output). Exit 2 blocks the call.
# No dependencies beyond POSIX tools, so it works on a stock macOS install.
set -u

KEEL_HOME="${KEEL_HOME:-$HOME/.keel}"
input="$(cat)"

here="$(cd "$(dirname "$0")" && pwd)"
. "$here/keel-lib.sh"
. "$here/keel-hooklib.sh"
hook_cwd="$(json_field cwd)"

raw="$(json_field file_path)"
[ -n "$raw" ] || raw="$(json_field notebook_path)"
[ -n "$raw" ] || exit 0
agent_id="$(json_field agent_id)"
agent_type="$(json_field agent_type)"

block() { echo "keel guard: $*" >&2; exit 2; }

editor=0; is_keel_editor && editor=1
writer=0; is_keel_writer && writer=1
home_real="$(cd -P "$KEEL_HOME" 2>/dev/null && pwd || printf '%s' "$KEEL_HOME")"
if ! path="$(canon_path "$raw")"; then
  # A path we can't resolve safely ("..", "." segments in a part that doesn't exist yet)
  case "$raw" in *"/.keel/"*|"$KEEL_HOME"*|"$home_real"*) block "unsafe path (contains . or .. segments): $raw" ;; esac
  [ "$editor" = 1 ] && block "unsafe path (contains . or .. segments): $raw"
  [ "$writer" = 1 ] && block "unsafe path (contains . or .. segments): $raw"
  exit 0
fi

pool_root="$home_real/repos/"
if [ "$writer" = 1 ]; then
  case "$path" in
    "$pool_root"*) ;;
    *) block "$agent_type may write only into the Keel store (features/<feature>/ or context/), never the repository; refused: $path" ;;
  esac
  sub="${path#"$pool_root"}"; sub="${sub#*/}"
  case "$sub" in
    features/*/state|features/*/state.*) block "$agent_type can't write Keel's state files: $path" ;;
    features/*/*|context/*) exit 0 ;;
    *) block "$agent_type may write only under features/<feature>/ or context/ in the Keel store; refused: $path" ;;
  esac
fi
case "$path" in
  "$pool_root"*/worktrees/wt-*) ;;           # inside some Keel pool worktree: checked below
  *)
    [ "$editor" = 1 ] && block "$agent_type may edit only inside its leased pool worktree; refused: $path"
    exit 0 ;;
esac

# Split ~/.keel/repos/<id>/worktrees/wt-N/<rest>
rel="${path#"$pool_root"}"
repo_id="${rel%%/*}"
after="${rel#*/worktrees/}"
wt="${after%%/*}"
meta="$home_real/repos/$repo_id/pool"
lock="$meta/$wt.lock"

[ -d "$lock" ] || block "$wt isn't leased; lease it with keel-pool.sh before editing ($path)"
[ -n "$agent_id" ] || block "edits inside pool worktrees must come from a Keel builder or test-writer agent, not the main session"

mkdir -p "$meta/agents"
bound_wt="$(cat "$meta/agents/$agent_id" 2>/dev/null || true)"
if [ -n "$bound_wt" ] && [ "$bound_wt" != "$wt" ]; then
  block "agent $agent_id is bound to $bound_wt and can't edit $wt"
fi

if [ -f "$lock/parallel" ]; then
  mkdir -p "$lock/claims"
  [ -n "$bound_wt" ] || printf '%s\n' "$wt" > "$meta/agents/$agent_id"
  key="$(printf '%s' "$path" | keel_hash)"   # one claim per exact path, no collisions between a/b_c and a/b/c
  if mkdir "$lock/claims/$key" 2>/dev/null; then   # atomic: two builders can't both claim the same file
    printf '%s\n' "$agent_id" > "$lock/claims/$key/agent"
    exit 0
  fi
  claim=""; i=0
  while [ -z "$claim" ] && [ "$i" -lt 20 ]; do claim="$(cat "$lock/claims/$key/agent" 2>/dev/null || true)"; i=$((i+1)); done
  if [ "$claim" != "$agent_id" ]; then
    block "$path belongs to another parallel builder (${claim:-being claimed}) in this task; edit only your subtask's files"
  fi
  exit 0
fi

owner="$(cat "$lock/agent" 2>/dev/null || true)"
if [ -z "$owner" ]; then
  printf '%s\n' "$agent_id" > "$lock/agent"
  printf '%s\n' "$wt" > "$meta/agents/$agent_id"
elif [ "$owner" != "$agent_id" ]; then
  block "$wt is bound to agent $owner; run 'keel-pool.sh rebind $wt' before handing it to another agent"
fi
exit 0
