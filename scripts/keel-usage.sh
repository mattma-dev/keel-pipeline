#!/usr/bin/env bash
# Token and cost tracking per stage, read from Claude Code's own session transcripts.
#
#   keel-usage.sh find-transcript <marker>
#       print the transcript (.jsonl) of the session that mentioned <marker>; used when the SessionStart
#       hook's line isn't in context
#   keel-usage.sh record <feature> <stage> <transcript>
#       add up the tokens this session and its subagents used since the stage's last "start" event, per
#       model, price them from config, and append one "usage" event per model to the run log
#
# Transcripts: <claude dir>/projects/<project>/<session>.jsonl, subagents in <session>/subagents/*.jsonl.
# Each reply is counted once (a reply can span several lines with the same message id).
# Prices are USD per million tokens, set in config.yaml as "price_<family>: input cache_write_5m
# cache_write_1h cache_read output". On a Claude subscription the cost is what the same tokens would
# cost on the API, not what you're billed.
# Needs python3; without it, usage is skipped (exit 0) and everything else still works.
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

store="$(keel_store)"
claude_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

need_python() {
  command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1 \
    || { echo "keel: usage tracking skipped: python3 not found" >&2; exit 0; }
}

find_transcript() {
  local marker="$1" f
  f="$(grep -lF -- "$marker" "$claude_dir"/projects/*/*.jsonl 2>/dev/null | while read -r x; do
         printf '%s %s\n' "$(date -r "$x" +%s 2>/dev/null || stat -c %Y "$x")" "$x"; done | sort -rn | head -1 | cut -d' ' -f2-)"
  [ -n "$f" ] || keel_die "no transcript mentions $marker"
  printf '%s\n' "$f"
}

record() {
  local feature="$1" stage="$2" transcript="$3" log
  [ -f "$transcript" ] || keel_die "no such transcript: $transcript"
  need_python
  log="$store/runs/$feature.jsonl"
  [ -f "$log" ] || keel_die "no run log for $feature"
  python3 - "$log" "$stage" "$transcript" \
    "$(keel_cfg price_opus '')" "$(keel_cfg price_sonnet '')" "$(keel_cfg price_haiku '')" \
    "$(keel_cfg price_haiku_long '')" "$(keel_cfg price_fable '')" "$feature" <<'PY'
import json, sys, os, glob, time, datetime
log, stage, transcript, p_opus, p_sonnet, p_haiku, p_haiku_long, p_fable, feature = sys.argv[1:10]

def prices(s):
    try:
        v = [float(x) for x in s.split()]
        return v if len(v) == 5 else None
    except ValueError:
        return None
table = {"opus": prices(p_opus), "sonnet": prices(p_sonnet), "haiku": prices(p_haiku), "fable": prices(p_fable)}
haiku_long = prices(p_haiku_long)

start = None
for line in open(log):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("stage") == stage and e.get("event") == "start":
        start = float(e["t"])
if start is None:
    sys.exit("keel: no start event for stage %s" % stage)
end = time.time()

def epoch(ts):
    try:
        return datetime.datetime.strptime(ts[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=datetime.timezone.utc).timestamp()
    except (TypeError, ValueError):
        return None

session = os.path.splitext(os.path.basename(transcript))[0]
files = [transcript] + sorted(glob.glob(os.path.join(os.path.dirname(transcript), session, "subagents", "*.jsonl")))
replies = {}
for f in files:
    for line in open(f, errors="replace"):
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if e.get("type") != "assistant":
            continue
        m = e.get("message") or {}
        u = m.get("usage")
        t = epoch(e.get("timestamp"))
        if not u or t is None or t < start - 1 or t > end + 1:
            continue
        key = m.get("id") or e.get("uuid")
        prev = replies.get(key)
        if prev is None or (u.get("output_tokens") or 0) >= (prev[1].get("output_tokens") or 0):
            replies[key] = (m.get("model") or "unknown", u)

def family(model):
    for f in ("opus", "sonnet", "haiku", "fable"):
        if f in model:
            return f
    return None

totals = {}
for model, u in replies.values():
    inp = u.get("input_tokens") or 0
    out = u.get("output_tokens") or 0
    cr = u.get("cache_read_input_tokens") or 0
    cw = u.get("cache_creation_input_tokens") or 0
    split = u.get("cache_creation") or {}
    w1h = split.get("ephemeral_1h_input_tokens") or 0
    w5m = split.get("ephemeral_5m_input_tokens") or 0
    if w1h + w5m != cw:          # no breakdown: treat it all as 5-minute writes
        w5m, w1h = cw, 0
    fam = family(model)
    p = table.get(fam) if fam else None
    if fam == "haiku" and haiku_long and inp + cr + cw > 100000:
        p = haiku_long
    cost = None
    if p:
        cost = (inp * p[0] + w5m * p[1] + w1h * p[2] + cr * p[3] + out * p[4]) / 1e6
    t = totals.setdefault(model, {"replies": 0, "input": 0, "cache_write": 0, "cache_read": 0, "output": 0, "cost": 0.0, "unpriced": False})
    t["replies"] += 1; t["input"] += inp; t["cache_write"] += cw; t["cache_read"] += cr; t["output"] += out
    if cost is None:
        t["unpriced"] = True
    else:
        t["cost"] += cost

now = int(time.time())
ts = datetime.datetime.fromtimestamp(now, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
with open(log, "a") as fh:
    for model, t in sorted(totals.items()):
        fh.write(json.dumps({"t": now, "ts": ts, "feature": feature, "stage": stage, "event": "usage", "model": model,
                             "replies": str(t["replies"]), "input": str(t["input"]), "cache_write": str(t["cache_write"]),
                             "cache_read": str(t["cache_read"]), "output": str(t["output"]),
                             "cost_usd": "%.4f" % t["cost"], "priced": "no" if t["unpriced"] else "yes"},
                            separators=(",", ":")) + "\n")
tok = sum(t["input"] + t["cache_write"] + t["cache_read"] + t["output"] for t in totals.values())
cost = sum(t["cost"] for t in totals.values())
note = "" if len(files) > 1 else " (no subagent transcripts found)"
print("usage %s: %d replies, %s tokens, $%.2f across %d model(s)%s" % (stage, sum(t["replies"] for t in totals.values()), format(tok, ","), cost, len(totals), note))
PY
}

cmd="${1:-}"; shift || true
case "$cmd" in
  find-transcript) [ $# -eq 1 ] || keel_die "usage: find-transcript <marker>"; find_transcript "$1" ;;
  record) [ $# -eq 3 ] || keel_die "usage: record <feature> <stage> <transcript>"; record "$1" "$2" "$3" ;;
  *) keel_die "usage: keel-usage.sh find-transcript|record ..." ;;
esac
