#!/usr/bin/env bash
# The acceptance ledger: one row per requirement and acceptance criterion of the spec (or, with no spec,
# per task), each with a status and a link to its evidence. It exists so "done" is a checked list, not
# something an agent declares: Review and the PR description read it, and anything not `pass` is shown first.
#
#   keel-accept.sh init <feature>       build or refresh the ledger from plan/spec.md and the plan's coverage
#                                       table; keeps the status and evidence of rows that still exist
#   keel-accept.sh sync <feature>       `unchecked` rows whose tasks are all committed become `built`
#                                       (run automatically after every state change)
#   keel-accept.sh verified <feature> [--evidence <ref>] [<id>...]
#                                       after a passing whole-feature check: `built` rows (or the given ids)
#                                       become `pass`, with the evidence link
#   keel-accept.sh set <feature> <id> <status> [evidence]
#   keel-accept.sh show <feature>       the ledger as a markdown table (also written to implement/acceptance.md)
#   keel-accept.sh summary <feature>    one line: "11 pass, 1 manual, 1 unchecked (13)"
#   keel-accept.sh gate <feature>       exit 1 unless every row is pass, manual or out-of-scope; prints the rest
#
# Statuses: unchecked | built (every task covering it is committed) | pass | fail | manual (a human has to
# check it, e.g. a launch on a device; set automatically when the text says so) | out-of-scope.
# Rows live in implement/acceptance.tsv: id, kind, status, tasks, evidence, text (separated by the control character 0x1F).
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

here="$(dirname "$0")"
st() { bash "$here/keel-state.sh" "$@"; }
sep="$(printf '\037')"   # a control character: unlike a tab it isn't IFS whitespace, so empty fields survive `read`
row() { printf '%s\037%s\037%s\037%s\037%s\037%s\n' "$@"; }

ledger() { printf '%s/implement/acceptance.tsv\n' "$(st dir "$1")"; }
md() { printf '%s/implement/acceptance.md\n' "$(st dir "$1")"; }
valid_status() { case "$1" in unchecked|built|pass|fail|manual|out-of-scope) ;; *) keel_die "status must be unchecked|built|pass|fail|manual|out-of-scope" ;; esac; }

# Candidate rows from the spec: "- R1: text" and "- AC3 (R1, R2): text" lines.
spec_rows() {
  awk -v SEP="$sep" '
    /^- (R|AC)[0-9]+[a-z]*([ (:]|$)/ {
      line=$0; sub(/^- /,"",line)
      id=line; sub(/[^A-Za-z0-9].*$/,"",id)
      text=line; if (index(text,":")>0) text=substr(text,index(text,":")+1); sub(/^[[:space:]]+/,"",text)
      kind=(id ~ /^AC/) ? "ac" : "req"
      printf "%s%s%s%s%s\n", id, SEP, kind, SEP, text
    }' "$1"
}
# Tasks from the plan: "### t1: title"
task_rows() {
  awk -v SEP="$sep" '/^### t[0-9][0-9a-z]*:/ {
    line=$0; sub(/^### /,"",line); id=line; sub(/:.*$/,"",id); text=line; sub(/^[^:]*:[[:space:]]*/,"",text)
    printf "%s%s%s%s%s\n", id, SEP, "task", SEP, text }' "$1" 2>/dev/null || true
}
# "R1 -> t3 t5" from the plan's coverage table rows: | R1 | t3, t5 |
coverage() {
  awk -F'|' -v SEP="$sep" '
    match($2, /^[[:space:]]*(R|AC)[0-9]+[a-z]*/) {   # the id may be followed by words: "R1 (10 modules)"
      id=substr($2, RSTART, RLENGTH); gsub(/[[:space:]]/,"",id); n=split($3,a,/[^a-z0-9]+/); t=""
      for (i=1;i<=n;i++) if (a[i] ~ /^t[0-9][0-9a-z]*$/ && index(" " t " ", " " a[i] " ")==0) t=t (t?" ":"") a[i]
      print id SEP t
    }' "$1" 2>/dev/null || true
}

init() {
  local f="$1" spec plan led old new tmp id kind text tasks status ev
  spec="$(st file "$f" spec)"; plan="$(st file "$f" planner)"
  led="$(ledger "$f")"; mkdir -p "$(dirname "$led")"
  old="$(mktemp)"; new="$(mktemp)"; tmp="$(mktemp)"
  [ -f "$led" ] && cp "$led" "$old" || : > "$old"
  coverage "$plan" > "$tmp"
  if [ -f "$spec" ] && [ -n "$(spec_rows "$spec")" ]; then spec_rows "$spec" > "$new"; else task_rows "$plan" > "$new"; fi
  : > "$led.tmp"
  while IFS="$sep" read -r id kind text; do
    [ -n "$id" ] || continue
    if [ "$kind" = task ]; then tasks="$id"; else tasks="$(awk -F"$sep" -v i="$id" '$1==i {print $2}' "$tmp" | head -1)"; fi
    status="$(awk -F"$sep" -v i="$id" '$1==i {print $3}' "$old" | head -1)"; ev="$(awk -F"$sep" -v i="$id" '$1==i {print $5}' "$old" | head -1)"
    if [ -z "$status" ]; then
      status=unchecked
      printf '%s' "$text" | grep -Eqi 'on a device|on device|manual|manually|emulator|by hand' && status=manual
    fi
    row "$id" "$kind" "$status" "$tasks" "$ev" "$text" >> "$led.tmp"
  done < "$new"
  mv "$led.tmp" "$led"; rm -f "$old" "$new" "$tmp"
  sync_rows "$f"; render "$f" >/dev/null
  summary "$f"
}

sync_rows() {
  local f="$1" led tmp id kind status tasks ev text t all
  led="$(ledger "$f")"; [ -f "$led" ] || return 0
  tmp="$(mktemp)"
  while IFS="$sep" read -r id kind status tasks ev text; do
    [ -n "$id" ] || continue
    if [ "$status" = unchecked ] && [ -n "$tasks" ]; then
      all=1; for t in $tasks; do [ -n "$(st get "$f" "task.$t")" ] || all=0; done
      [ "$all" = 1 ] && status=built
    fi
    row "$id" "$kind" "$status" "$tasks" "$ev" "$text" >> "$tmp"
  done < "$led"
  mv "$tmp" "$led"
}

verified() {
  local f="$1" evidence="" ids="" led tmp id kind status tasks ev text
  shift
  while [ $# -gt 0 ]; do
    case "$1" in --evidence) evidence="${2:-}"; shift 2 ;; *) ids="$ids $1"; shift ;; esac
  done
  led="$(ledger "$f")"; [ -f "$led" ] || keel_die "no ledger for $f; run init"
  tmp="$(mktemp)"
  while IFS="$sep" read -r id kind status tasks ev text; do
    [ -n "$id" ] || continue
    if [ "$status" = built ]; then
      if [ -z "$ids" ] || printf ' %s ' "$ids" | grep -q " $id "; then status=pass; [ -z "$evidence" ] || ev="$evidence"; fi
    fi
    row "$id" "$kind" "$status" "$tasks" "$ev" "$text" >> "$tmp"
  done < "$led"
  mv "$tmp" "$led"; render "$f" >/dev/null; summary "$f"
}

set_row() {
  local f="$1" want="$2" status="$3" evidence="${4:-}" led tmp id kind s tasks ev text found=0
  valid_status "$status"
  led="$(ledger "$f")"; [ -f "$led" ] || keel_die "no ledger for $f; run init"
  tmp="$(mktemp)"
  while IFS="$sep" read -r id kind s tasks ev text; do
    [ -n "$id" ] || continue
    if [ "$id" = "$want" ]; then s="$status"; [ -z "$evidence" ] || ev="$evidence"; found=1; fi
    row "$id" "$kind" "$s" "$tasks" "$ev" "$text" >> "$tmp"
  done < "$led"
  [ "$found" = 1 ] || { rm -f "$tmp"; keel_die "no row $want in the ledger"; }
  mv "$tmp" "$led"; render "$f" >/dev/null; echo "$want → $status"
}

count() { awk -F"$sep" -v s="$2" '$3==s' "$(ledger "$1")" | wc -l | tr -d ' '; }
summary() {
  local f="$1" led parts="" s n total
  led="$(ledger "$f")"; [ -f "$led" ] || { echo "no ledger"; return 0; }
  total="$(wc -l < "$led" | tr -d ' ')"
  for s in pass built manual unchecked fail out-of-scope; do
    n="$(count "$f" "$s")"; [ "$n" = 0 ] || parts="$parts${parts:+, }$n $s"
  done
  echo "${parts:-empty} ($total)"
}

render() {
  local f="$1" led out id kind status tasks ev text
  led="$(ledger "$f")"; out="$(md "$f")"
  [ -f "$led" ] || keel_die "no ledger for $f; run init"
  {
    printf '# Acceptance: %s\n\n**Summary**: %s\n\n' "$f" "$(summary "$f")"
    printf '| ID | Criterion | Tasks | Status | Evidence |\n| --- | --- | --- | --- | --- |\n'
    while IFS="$sep" read -r id kind status tasks ev text; do
      [ -n "$id" ] || continue
      printf '| %s | %s | %s | %s | %s |\n' "$id" "$(printf '%s' "$text" | cut -c1-110)" "${tasks:--}" "$status" "${ev:--}"
    done < "$led"
  } > "$out.tmp" && mv "$out.tmp" "$out"
  cat "$out"
}

gate() {
  local f="$1" led open
  led="$(ledger "$f")"; [ -f "$led" ] || keel_die "no ledger for $f; run init"
  open="$(awk -F"$sep" '$3!="pass" && $3!="manual" && $3!="out-of-scope" {printf "%s [%s] %s\n", $1, $3, $6}' "$led")"
  if [ -n "$open" ]; then printf 'Not yet accepted:\n%s\n' "$open"; return 1; fi
  echo "all rows accepted"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  init)     [ $# -eq 1 ] || keel_die "usage: init <feature>"; init "$1" ;;
  sync)     [ $# -eq 1 ] || keel_die "usage: sync <feature>"; sync_rows "$1"; [ ! -f "$(ledger "$1")" ] || render "$1" >/dev/null ;;
  verified) [ $# -ge 1 ] || keel_die "usage: verified <feature> [--evidence <ref>] [<id>...]"; verified "$@" ;;
  set)      [ $# -ge 3 ] || keel_die "usage: set <feature> <id> <status> [evidence]"; set_row "$1" "$2" "$3" "${4:-}" ;;
  show)     [ $# -eq 1 ] || keel_die "usage: show <feature>"; render "$1" ;;
  summary)  [ $# -eq 1 ] || keel_die "usage: summary <feature>"; summary "$1" ;;
  gate)     [ $# -eq 1 ] || keel_die "usage: gate <feature>"; gate "$1" ;;
  *) keel_die "usage: keel-accept.sh init|sync|verified|set|show|summary|gate ..." ;;
esac
