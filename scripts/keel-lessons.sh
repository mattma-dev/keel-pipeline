#!/usr/bin/env bash
# Lessons: every mistake Keel fixes can become a rule, so the same mistake isn't made twice.
# Lessons are proposed during a run and applied only after a human approves them (at archive).
#
#   keel-lessons.sh propose <feature> <source> <target> <rule>
#       source: what taught it (e.g. build_fail:t2, review:t3, ci, deviation:t1, gate1)
#       target: constitution | context:<file.md> (a knowledge-base file)
#       prints the lesson id (L1, L2, …); an identical rule isn't proposed twice
#   keel-lessons.sh list <feature> [proposed|applied|rejected]
#   keel-lessons.sh apply <feature> <id>     write the rule into its target, mark it applied
#   keel-lessons.sh reject <feature> <id>
#
# Stored in features/<feature>/lessons.tsv: id, status, source, target, rule (tab-separated).
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

store="$(keel_store)"
file() { printf '%s/features/%s/lessons.tsv\n' "$store" "$1"; }
clean() { printf '%s' "$1" | tr '\t\n' '  ' | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//'; }

propose() {
  local f="$1" src="$2" target="$3" rule n lf
  rule="$(clean "$4")"
  [ -n "$rule" ] || keel_die "empty rule"
  case "$target" in
    constitution) ;;
    context:*/*|context:.*) keel_die "context targets are a file name in the knowledge base, without a path: $target" ;;
    context:*.md) ;;
    *) keel_die "target must be constitution or context:<file.md>" ;;
  esac
  lf="$(file "$f")"; mkdir -p "$(dirname "$lf")"; touch "$lf"
  if awk -F'\t' -v r="$rule" '$5 == r {found=1} END {exit !found}' "$lf"; then
    awk -F'\t' -v r="$rule" '$5 == r {print $1; exit}' "$lf"; return 0
  fi
  if grep -qF -- "- $rule (" "$store/constitution.md" 2>/dev/null; then
    echo "already in the constitution" >&2; return 0
  fi
  n=$(( $(wc -l < "$lf" | tr -d ' ') + 1 ))
  printf 'L%s\tproposed\t%s\t%s\t%s\n' "$n" "$(clean "$src")" "$target" "$rule" >> "$lf"
  echo "L$n"
}

list() {
  local lf; lf="$(file "$1")"
  [ -s "$lf" ] || { echo "(no lessons)"; return 0; }
  awk -F'\t' -v s="${2:-}" 's == "" || $2 == s {printf "%s [%s] %s → %s: %s\n", $1, $2, $3, $4, $5}' "$lf"
}

set_status() {
  local lf tmp; lf="$(file "$1")"; tmp="$(mktemp)"
  awk -F'\t' -v OFS='\t' -v id="$2" -v st="$3" '$1 == id {$2 = st} {print}' "$lf" > "$tmp" && mv "$tmp" "$lf"
}

field() { awk -F'\t' -v id="$2" -v c="$3" '$1 == id {print $c; exit}' "$(file "$1")"; }

apply() {
  local f="$1" id="$2" status target rule dest line
  status="$(field "$f" "$id" 2)"
  [ -n "$status" ] || keel_die "no lesson $id for $f"
  [ "$status" = proposed ] || { echo "$id is already $status"; return 0; }
  target="$(field "$f" "$id" 4)"; rule="$(field "$f" "$id" 5)"
  case "$target" in
    constitution) dest="$store/constitution.md" ;;
    context:*) dest="$store/context/${target#context:}" ;;
  esac
  [ -f "$dest" ] || keel_die "target file doesn't exist: $dest"
  grep -q '^## Lessons learned' "$dest" || printf '\n## Lessons learned\n' >> "$dest"
  line="- $rule ($f, $(date +%Y-%m-%d))"
  printf '%s\n' "$line" >> "$dest"
  set_status "$f" "$id" applied
  echo "applied $id to $(basename "$dest") ($(wc -l < "$dest" | tr -d ' ') lines)"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  propose) [ $# -eq 4 ] || keel_die "usage: propose <feature> <source> <target> <rule>"; propose "$@" ;;
  list)    [ $# -ge 1 ] || keel_die "usage: list <feature> [status]"; list "$1" "${2:-}" ;;
  apply)   [ $# -eq 2 ] || keel_die "usage: apply <feature> <id>"; apply "$1" "$2" ;;
  reject)  [ $# -eq 2 ] || keel_die "usage: reject <feature> <id>"; set_status "$1" "$2" rejected; echo "rejected $2" ;;
  *) keel_die "usage: keel-lessons.sh propose|list|apply|reject ..." ;;
esac
