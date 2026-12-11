#!/usr/bin/env bash
# Run a task's or feature's checks in its worktree, with no model involved: format, lint, build, unit
# tests, plus any extra commands. Prints a short report and optionally writes it to an evidence file.
#
#   keel-verify.sh <wt> [--full] [--extra "<command>"]... [--out <file>]
#
#   default mode  incremental: the config's commands as they are (Gradle's up-to-date checks are trusted)
#   --full        for a whole feature or slice: `clean` first, then `--rerun-tasks` on every Gradle command
#   --extra       a task's own verification command, run after the config's (repeatable)
#   --out         also write the report to this file (e.g. the task's evidence file)
#
# Every ./gradlew command gets --no-watch-fs (the daemon's file watcher can miss edits made outside Gradle
# and report stale UP-TO-DATE results). Commands run from <wt>/<project_dir>, in order, and stop at the first
# failure. A missing build or test command is a FAIL: Keel never commits work it couldn't check. The format
# command is an auto-fix: files it changes are listed (so a task that reformats files it doesn't own gets
# caught), and only its exit code can fail it.
# Exit 0 = PASS, 1 = FAIL. Run it with the Bash tool's longest timeout, or in the background for a slow build.
set -uo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

wt="${1:-}"; [ -d "$wt" ] || keel_die "usage: keel-verify.sh <wt> [--full] [--extra <cmd>]... [--out <file>]"
shift
full=0; out=""; extras=()
while [ $# -gt 0 ]; do
  case "$1" in
    --full) full=1; shift ;;
    --extra) [ -n "${2:-}" ] || keel_die "--extra needs a command"; extras+=("$2"); shift 2 ;;
    --out) [ -n "${2:-}" ] || keel_die "--out needs a file"; out="$2"; shift 2 ;;
    *) keel_die "unknown option: $1" ;;
  esac
done

project_dir="$(cd "$wt" && keel_cfg project_dir .)"
format_cmd="$(cd "$wt" && keel_cfg format_cmd '')"
lint_cmd="$(cd "$wt" && keel_cfg lint_cmd '')"
build_cmd="$(cd "$wt" && keel_cfg build_cmd '')"
test_cmd="$(cd "$wt" && keel_cfg test_cmd '')"
base="$(cd "$wt" && bash "$(dirname "$0")/keel-branch.sh" base-ref 2>/dev/null || echo main)"
dir="$wt/$project_dir"; [ -d "$dir" ] || dir="$wt"

mode="incremental"; [ "$full" = 1 ] && mode="full"
rows=""; fail=0; failed_label=""; failed_log=""; fmt_changed=""
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

prep() {   # add the Gradle flags Keel always wants
  local c="$1" rest
  case "$c" in
    ./gradlew|./gradlew\ *)
      rest="${c#./gradlew}"; rest="${rest# }"
      case "$rest" in *--no-watch-fs*) ;; *) rest="--no-watch-fs${rest:+ $rest}" ;; esac
      if [ "$full" = 1 ]; then case "$rest" in *--rerun-tasks*|*clean*) ;; *) rest="$rest --rerun-tasks" ;; esac; fi
      c="./gradlew $rest" ;;
  esac
  printf '%s' "$c"
}

step() {   # step <label> <command>
  local label="$1" cmd start rc log
  [ -n "$2" ] || return 0
  if [ "$fail" = 1 ]; then rows="$rows| $label | \`$2\` | - | skipped (earlier failure) |
"; return 0; fi
  cmd="$(prep "$2")"; log="$tmp/$(printf '%s' "$label" | tr -c 'a-zA-Z0-9' '_').log"
  start="$(date +%s)"
  ( cd "$dir" && eval "$cmd" ) > "$log" 2>&1; rc=$?
  rows="$rows| $label | \`$cmd\` | $rc | $(( $(date +%s) - start ))s |
"
  if [ "$rc" != 0 ]; then fail=1; failed_label="$label"; failed_log="$log"; fi
}

if [ -z "$build_cmd" ] || [ -z "$test_cmd" ]; then
  report="FAIL: no build/test command configured. Keel never commits work it couldn't check; set build_cmd and test_cmd in config.yaml."
else
  if [ "$full" = 1 ]; then case "$build_cmd" in ./gradlew*) step clean "./gradlew clean" ;; esac; fi
  if [ -n "$format_cmd" ]; then
    before="$(git -C "$wt" status --porcelain --untracked-files=all | sort)"
    step format "$format_cmd"
    after="$(git -C "$wt" status --porcelain --untracked-files=all | sort)"
    fmt_changed="$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed 's/^ *[A-Z?]* *//' | head -20)"
  fi
  step lint "$lint_cmd"; step build "$build_cmd"; step test "$test_cmd"
  i=0; for e in "${extras[@]:-}"; do [ -n "$e" ] || continue; i=$((i+1)); step "extra $i" "$e"; done
  verdict="PASS"; [ "$fail" = 1 ] && verdict="FAIL"
  report="$verdict ($mode, $(date -u +%Y-%m-%dT%H:%MZ))

| Step | Command | Exit | Time |
| --- | --- | --- | --- |
$rows"
  if [ "$fail" = 1 ]; then
    report="$report
Failed at $failed_label. Last 40 lines:
\`\`\`
$(tail -40 "$failed_log")
\`\`\`
"
  fi
  [ -z "$fmt_changed" ] || report="$report
Files the format step changed (undo any that aren't the task's own):
$(printf '%s\n' "$fmt_changed" | sed 's/^/- /')
"
  report="$report
Changes: $(git -C "$wt" status --short | wc -l | tr -d ' ') uncommitted file(s); $(git -C "$wt" log --oneline "$base..HEAD" 2>/dev/null | wc -l | tr -d ' ') commit(s) on top of $base; $(git -C "$wt" diff --stat "$base" 2>/dev/null | tail -1 | sed 's/^ *//')"
fi

printf '%s\n' "$report"
[ -z "$out" ] || { mkdir -p "$(dirname "$out")"; printf '# Verification\n\n%s\n' "$report" > "$out"; }
case "$report" in PASS*) exit 0 ;; *) exit 1 ;; esac
