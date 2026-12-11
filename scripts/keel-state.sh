#!/usr/bin/env bash
# Per-feature stage state, so chains can resume and gates can't be skipped.
# State lives in ~/.keel/repos/<id>/features/<feature>/state as "key=value" lines.
# There is deliberately no "current feature": several sessions can run different features at once,
# so every command names its feature (or the skill infers it and confirms).
#
#   keel-state.sh new <feature>           create a feature's folder; exit 1 if it already exists
#   keel-state.sh exists <feature>        exit 0 if the feature exists
#   keel-state.sh list                    active features (not merged or stopped) with their progress
#   keel-state.sh approve-plan <feature>  Gate 1: record approval of the plan exactly as it is now
#   keel-state.sh plan-ok <feature>       exit 0 only if the plan is approved and unchanged since
#   keel-state.sh reset-plan <feature>    a new or revised plan needs approving again (gate1=pending)
#   keel-state.sh get <feature> <key>
#   keel-state.sh set <feature> <key> <value>
#   keel-state.sh show <feature>
#   keel-state.sh dir <feature>           print the feature's folder
#   keel-state.sh file <feature> <name>   the canonical file or folder for a named artifact, in the feature's
#                                         layout (creates its parent folder). Names: brief, spec, sources,
#                                         context-load, research, decisions, architect, planner, checker,
#                                         summary, review, implementation-state. A feature made before this
#                                         layout (spec.md, research.md, options.md, plan.md, check.md at the
#                                         top) still resolves to its old files.
#   keel-state.sh render-state <feature>  rewrite implement/implementation-state.md (task and slice status)
#                                         from the state file; done automatically after every `set`
#   keel-state.sh path <feature> <kind> <id> [title]
#                                         the file (or folder) for a task or slice artifact, named so you can
#                                         tell what it is: <id>-<short-title>.md, e.g. evidence/t3-nine-library-modules.md.
#                                         kind: evidence | review | pr | ui (ui is a folder). The first call
#                                         with a title remembers the short title (slug.<id>), so later calls
#                                         from any session print the same name. Creates the parent folder.
#
# Feature folder:  <feature>/            brief.md  state  lessons.tsv
#                    plan/               spec.md  sources/  context-load.md  research/  decisions.md
#                                        architect.md  planner.md  checker.md  summary.md
#                    implement/          implementation-state.md  acceptance.md  evidence/  review.md  review/  pr/
# The feature is named after its ticket when there is one: proj-412-biometric-login.
#
# Keys Keel uses: research, innovate, plan, execute, review = pending|done|skipped
#                 gate1 = approved|rejected   push = approved|deferred   gate2 = ready|merged
#                 task.<id> = <commit>        (a task that passed its checks and was committed)
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

store="$(keel_store)"

fdir() { printf '%s/features/%s\n' "$store" "$1"; }

valid_feature() { printf '%s' "$1" | grep -Eq '^[a-z0-9][a-z0-9-]{0,63}$' || keel_die "feature names are lowercase-kebab-case: '$1'"; }
# "rescue" would clash with keel/rescue/<wt>-<time> branches.
reserved() { [ "$1" != rescue ] || keel_die "'rescue' is reserved; pick another feature name"; }

get() {
  local file; file="$(fdir "$1")/state"
  [ -f "$file" ] || { echo ""; return; }
  awk -v k="$2" 'index($0, k "=") == 1 {v = substr($0, length(k) + 2)} END {print v}' "$file"
}

set_kv() {   # serialized per feature, so two sessions can't lose each other's writes
  local dir file tmp lock waited=0; dir="$(fdir "$1")"; file="$dir/state"; lock="$dir/.state.lock"
  mkdir -p "$dir"; touch "$file"
  until mkdir "$lock" 2>/dev/null; do
    sleep 1; waited=$((waited+1))
    [ "$waited" -lt 15 ] || { rmdir "$lock" 2>/dev/null || true; }   # a lock older than 15s was left by a killed run
  done
  tmp="$(mktemp)"
  awk -v k="$2" 'index($0, k "=") != 1' "$file" > "$tmp" || true
  printf '%s=%s\n' "$2" "$3" >> "$tmp"
  mv "$tmp" "$file"
  rmdir "$lock" 2>/dev/null || true
}

artifact_file() {   # artifact_file <feature> <name>
  local d new old; d="$(fdir "$1")"
  case "$2" in
    brief)                new=brief.md;                          old=brief.md ;;
    spec)                 new=plan/spec.md;                      old=spec.md ;;
    sources)              new=plan/sources;                      old=spec ;;
    context-load)         new=plan/context-load.md;              old=research.md ;;
    research)             new=plan/research;                     old=research ;;
    decisions)            new=plan/decisions.md;                 old=decisions.md ;;
    architect)            new=plan/architect.md;                 old=options.md ;;
    planner|plan)         new=plan/planner.md;                   old=plan.md ;;
    checker)              new=plan/checker.md;                   old=check.md ;;
    summary)              new=plan/summary.md;                   old=summary.md ;;
    review)               new=implement/review.md;               old=review.md ;;
    implementation-state) new=implement/implementation-state.md; old=$new ;;
    *) keel_die "unknown artifact '$2' (brief spec sources context-load research decisions architect planner checker summary review implementation-state)" ;;
  esac
  if [ ! -e "$d/$new" ] && [ -e "$d/$old" ]; then printf '%s/%s\n' "$d" "$old"; else printf '%s/%s\n' "$d" "$new"; fi
}

plan_file() { artifact_file "$1" planner; }
plan_hash() { local p; p="$(plan_file "$1")"; [ -f "$p" ] || keel_die "no plan (plan/planner.md) for $1"; keel_hash < "$p"; }

plan_ok() {
  local want have
  [ "$(get "$1" gate1)" = approved ] || { echo "plan for $1 isn't approved (gate1=$(get "$1" gate1))" >&2; return 1; }
  want="$(get "$1" plan_sha)"; have="$(plan_hash "$1")"
  [ -n "$want" ] && [ "$want" = "$have" ] || { echo "the plan for $1 changed after it was approved; approve it again at Gate 1" >&2; return 1; }
  echo "plan approved and unchanged"
}

slugify() {   # lowercase kebab-case, at most 6 words and 48 characters
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' \
    | cut -d- -f1-6 | cut -c1-48 | sed -E 's/-+$//'
}

artifact_path() {   # artifact_path <feature> <kind> <id> [title]
  local f="$1" kind="$2" id="$3" title="${4:-}" slug dir ext=".md" p
  printf '%s' "$id" | grep -Eq '^[a-z0-9]+$' || keel_die "artifact ids are lowercase letters and digits (t1, t3a, s2): '$id'"
  slug="$(get "$f" "slug.$id")"
  if [ -z "$slug" ] && [ -n "$title" ]; then
    slug="$(slugify "$title")"; [ -z "$slug" ] || set_kv "$f" "slug.$id" "$slug"
  fi
  case "$kind" in
    evidence) dir=implement/evidence;    old=evidence ;;
    review)   dir=implement/review;      old=review ;;
    pr)       dir=implement/pr;          old=pr ;;
    ui)       dir=implement/evidence/ui; old=evidence/ui; ext="" ;;
    *) keel_die "unknown artifact kind '$kind' (evidence, review, pr, ui)" ;;
  esac
  # a feature made with the older layout keeps its folders
  if [ -d "$(fdir "$f")/$old" ] && [ ! -d "$(fdir "$f")/$dir" ]; then dir="$old"; fi
  p="$(fdir "$f")/$dir/$id${slug:+-$slug}$ext"
  if [ "$kind" = ui ]; then mkdir -p "$p"; else mkdir -p "$(dirname "$p")"; fi
  printf '%s\n' "$p"
}

render_state() {   # rewrite implement/implementation-state.md from the state file
  local f="$1" dir plan out prefix overall tasks slices s ids id title commit st n rows pr merged ci tip accept=""
  dir="$(fdir "$f")"; plan="$(plan_file "$f")"
  [ -f "$plan" ] || return 0
  if [ -f "$dir/implement/acceptance.tsv" ]; then
    bash "$(dirname "$0")/keel-accept.sh" sync "$f" >/dev/null 2>&1 || true
    accept="$(bash "$(dirname "$0")/keel-accept.sh" summary "$f" 2>/dev/null || true)"
  fi
  out="$dir/implement/implementation-state.md"; mkdir -p "$dir/implement"
  prefix="$(keel_cfg branch_prefix keel)"
  slices="$(get "$f" slices)"
  n=0; for id in $(grep -E '^### t[0-9a-z]+:' "$plan" | sed -E 's/^### (t[0-9a-z]+):.*/\1/'); do [ -n "$(get "$f" "task.$id")" ] && n=$((n+1)); done
  if   [ "$(get "$f" gate2)" = merged ]; then overall="MERGED"
  elif [ "$(get "$f" push)" = approved ] && grep -q '^slice\..*\.pr=' "$dir/state" 2>/dev/null; then overall="PR OPEN"
  elif [ "$(get "$f" push)" = approved ]; then overall="PUSHED"
  elif [ "$(get "$f" review)" = done ]; then overall="REVIEWED"
  elif [ "$(get "$f" execute)" = done ]; then overall="BUILT"
  elif [ "$n" -gt 0 ]; then overall="BUILDING"
  elif [ "$(get "$f" gate1)" = approved ]; then overall="APPROVED"
  else overall="PLANNING"; fi
  {
    printf '# Implementation State: %s\n\n' "$f"
    printf '**Status**: %s  \n' "$overall"
    [ -z "$accept" ] || printf '**Acceptance**: %s (see acceptance.md)  \n' "$accept"
    printf '**Updated**: %s\n\n' "$(date -u +%Y-%m-%dT%H:%MZ)"
    if [ -n "$slices" ]; then
      printf '## Slices (stacked PRs, merged in order)\n| Slice | Tasks | Branch | PR | Merged | CI |\n|-------|-------|--------|----|--------|----|\n'
      for s in $slices; do
        id="${s%%:*}"; tasks="${s#*:}"
        pr="$(get "$f" "slice.$id.pr")"; merged="$(get "$f" "slice.$id.merged")"; ci="$(get "$f" "ci.$id")"
        if [ -n "$pr" ]; then pr="#$pr"; else pr="-"; fi
        printf '| %s | %s | %s/%s--%s | %s | %s | %s |\n' "$id" "$tasks" "$prefix" "$f" "$id" "$pr" "${merged:--}" "${ci:--}"
      done
      printf '\n'
    fi
    printf '## Task status\n| Task | Title | Status | Commit |\n|------|-------|--------|--------|\n'
    grep -E '^### t[0-9a-z]+:' "$plan" | while IFS= read -r line; do
      id="$(printf '%s' "$line" | sed -E 's/^### (t[0-9a-z]+):.*/\1/')"; title="$(printf '%s' "$line" | sed -E 's/^### t[0-9a-z]+:[[:space:]]*//')"
      commit="$(get "$f" "task.$id")"
      if [ -n "$commit" ]; then st="COMMITTED"; commit="$(printf '%s' "$commit" | cut -c1-9)"; else st="PENDING"; commit="-"; fi
      printf '| %s | %s | %s | %s |\n' "$id" "$title" "$st" "$commit"
    done
  } > "$out.tmp" && mv "$out.tmp" "$out"
}

list() {
  local d f g1 g2 any=0
  for d in "$store"/features/*/; do
    [ -d "$d" ] || continue
    f="$(basename "$d")"
    g1="$(get "$f" gate1)"; g2="$(get "$f" gate2)"
    [ "$g2" = merged ] || [ "$g1" = rejected ] && continue
    any=1
    printf '%s  plan=%s gate1=%s execute=%s review=%s push=%s gate2=%s\n' "$f" \
      "$(get "$f" plan)" "${g1:-}" "$(get "$f" execute)" "$(get "$f" review)" "$(get "$f" push)" "${g2:-}"
  done
  [ "$any" = 1 ] || echo "(no active features)"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  new)     valid_feature "${1:-}"; reserved "$1"; mkdir -p "$store/features"
           mkdir "$(fdir "$1")" 2>/dev/null || keel_die "feature '$1' already exists"; echo "$1" ;;
  exists)  [ -d "$(fdir "${1:-}")" ] ;;
  approve-plan) valid_feature "${1:-}"; h="$(plan_hash "$1")"; set_kv "$1" plan_sha "$h"; set_kv "$1" gate1 approved; render_state "$1" 2>/dev/null || true; echo "plan for $1 approved at $h" ;;
  plan-ok) valid_feature "${1:-}"; plan_ok "$1" ;;
  reset-plan) valid_feature "${1:-}"; set_kv "$1" gate1 pending; set_kv "$1" plan_sha ""; echo "plan for $1 needs approval" ;;
  list)    list ;;
  get)     get "$1" "$2" ;;
  set)     valid_feature "$1"; set_kv "$1" "$2" "$3"; render_state "$1" 2>/dev/null || true ;;
  show)    cat "$(fdir "$1")/state" 2>/dev/null || echo "(no state)" ;;
  dir)     fdir "$1" ;;
  file)    valid_feature "${1:-}"; [ -n "${2:-}" ] || keel_die "usage: file <feature> <name>"
           p="$(artifact_file "$1" "$2")"; case "$2" in sources|research) mkdir -p "$p" ;; *) mkdir -p "$(dirname "$p")" ;; esac; printf '%s\n' "$p" ;;
  render-state) valid_feature "${1:-}"; render_state "$1"; artifact_file "$1" implementation-state ;;
  path)    valid_feature "${1:-}"; [ -n "${3:-}" ] || keel_die "usage: path <feature> <evidence|review|pr|ui> <id> [title]"; artifact_path "$1" "$2" "$3" "${4:-}" ;;
  *) keel_die "usage: keel-state.sh new|exists|list|approve-plan|plan-ok|reset-plan|get|set|show|dir|file|render-state|path ..." ;;
esac
