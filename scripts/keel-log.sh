#!/usr/bin/env bash
# Append-only run log, one JSON object per line, in ~/.keel/repos/<id>/runs/<feature>.jsonl
#
#   keel-log.sh event <feature> <stage> <event> [key=value ...]
#       events used by Keel: start, end, gate, revision, build_fail, ui_fail, committed, ci_fail,
#       finding, escalation, pr_opened, merged; "usage" events come from keel-usage.sh
#   keel-log.sh summary <feature>
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

runs="$(keel_store)/runs"; mkdir -p "$runs"

# JSON string escaping: backslash, quote, and control characters (newlines and tabs become \n and \t)
esc() {
  printf '%s' "$1" | awk 'BEGIN { ORS = "" }
    { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, ""); gsub(/[\001-\010\013\014\016-\037]/, "")
      if (NR > 1) printf "\\n"; print }'
}

event() {
  local feature="$1" stage="$2" ev="$3"; shift 3
  local line kv k v
  line="{\"t\":$(date +%s),\"ts\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"feature\":\"$(esc "$feature")\",\"stage\":\"$(esc "$stage")\",\"event\":\"$(esc "$ev")\""
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    line="$line,\"$(esc "$k")\":\"$(esc "$v")\""
  done
  printf '%s}\n' "$line" >> "$runs/$feature.jsonl"
}

summary() {
  local f="$runs/$1.jsonl"
  [ -f "$f" ] || keel_die "no run log for feature '$1'"
  awk '
    function field(name,   re, s) {
      re = "\"" name "\":\"?[^,\"}]*"
      if (match($0, re)) { s = substr($0, RSTART, RLENGTH); sub(/^"[^"]*":"?/, "", s); return s }
      return ""
    }
    {
      t = field("t") + 0; st = field("stage"); ev = field("event")
      if (ev == "usage") {
        tk = field("input") + field("cache_write") + field("cache_read") + field("output")
        utok[st] += tk; ucost[st] += field("cost_usd"); mtok[field("model")] += tk; mcost[field("model")] += field("cost_usd")
        ttok += tk; tcost += field("cost_usd"); if (field("priced") == "no") unpriced = 1
        if (!(st in useen)) { useen[st] = 1; uorder[++un] = st }
        next
      }
      if (ev == "start") open[st] = t
      else if (ev == "end" && (st in open)) { dur[st] += t - open[st]; delete open[st]; if (!(st in seen)) { seen[st]=1; order[++n]=st } }
      else counts[ev]++
    }
    END {
      print "Stage durations (minutes):"
      for (i = 1; i <= n; i++) printf "  %-10s %6.1f\n", order[i], dur[order[i]] / 60
      print "Events:"
      for (e in counts) printf "  %-12s %d\n", e, counts[e]
      if (un > 0) {
        print "Tokens and API-equivalent cost by stage:"
        for (i = 1; i <= un; i++) printf "  %-10s %12d  $%8.2f\n", uorder[i], utok[uorder[i]], ucost[uorder[i]]
        printf "  %-10s %12d  $%8.2f\n", "total", ttok, tcost
        print "By model:"
        for (m in mtok) printf "  %-24s %12d  $%8.2f\n", m, mtok[m], mcost[m]
        if (unpriced) print "  (some models had no price in config.yaml; their cost counts as 0)"
      }
    }' "$f"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  event)   [ $# -ge 3 ] || keel_die "usage: keel-log.sh event <feature> <stage> <event> [k=v ...]"; event "$@" ;;
  summary) [ $# -ge 1 ] || keel_die "usage: keel-log.sh summary <feature>"; summary "$1" ;;
  *) keel_die "usage: keel-log.sh event|summary ..." ;;
esac
