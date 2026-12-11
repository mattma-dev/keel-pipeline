#!/usr/bin/env bash
# Spec intake: a spec can be a file, a ticket, a link, attached files, or the prompt text itself.
#
#   keel-spec.sh refs <text>            list the spec references found in the text, one per line:
#                                       file:<path> | jira:<KEY-123> | github:<number> | <kind>:<url>
#                                       (kind: github-issue, figma, confluence, gdoc, notion, jira, url)
#   keel-spec.sh add <feature> <file>   copy a spec file into the feature's plan/sources folder (the original is
#                                       never touched) and record it in sources.md
#   keel-spec.sh note <feature> <kind> <ref> [status]
#                                       record a non-file source (ticket, link, prompt) in sources.md
#   keel-spec.sh dir <feature>          print the feature's spec sources folder
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"
keel_require_setup

store="$(keel_store)"
root="$(keel_main_root)"
sdir() {   # the feature's spec sources: plan/sources (an older feature keeps its spec/ folder)
  local d="$store/features/$1"
  if [ -d "$d/spec" ] && [ ! -d "$d/plan/sources" ]; then printf '%s/spec\n' "$d"; else printf '%s/plan/sources\n' "$d"; fi
}
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

record() {   # feature, kind, ref, status
  local d; d="$(sdir "$1")"; mkdir -p "$d"
  [ -f "$d/sources.md" ] || printf '# Spec sources\n\n| Kind | Source | Read at | Status |\n| --- | --- | --- | --- |\n' > "$d/sources.md"
  printf '| %s | %s | %s | %s |\n' "$2" "$3" "$(now)" "${4:-read}" >> "$d/sources.md"
}

refs() {
  local text="$*" w u kind
  # URLs first, classified by host
  { printf '%s\n' "$text" | grep -Eo 'https?://[^[:space:]<>"'"'"')]+' || true; } | sed 's/[.,;:]$//' | sort -u | while read -r u; do
    case "$u" in
      *github.com/*/issues/*|*github.com/*/pull/*) kind=github-issue ;;
      *figma.com/*) kind=figma ;;
      *atlassian.net/wiki/*|*confluence*) kind=confluence ;;
      *atlassian.net/browse/*|*jira*) kind=jira ;;
      *docs.google.com/*) kind=gdoc ;;
      *notion.so/*|*notion.site/*) kind=notion ;;
      *) kind=url ;;
    esac
    printf '%s:%s\n' "$kind" "$u"
  done
  # Text without URLs, for keys, issue numbers and paths
  local rest; rest="$(printf '%s\n' "$text" | sed -E 's#https?://[^[:space:]]+##g')"
  # Jira-style keys, minus common non-ticket acronyms (UTF-8, ISO-8601, SHA-256, ...)
  # (no \b: macOS grep doesn't support it)
  printf '%s\n' "$rest" | grep -Eo '(^|[^A-Za-z0-9_])[A-Z][A-Z0-9]{1,9}-[0-9]+' | sed -E 's/^[^A-Z]//' \
    | grep -Ev '^(UTF|ISO|SHA|RFC|MD|AES|HTTP|TLS|SSL|API|SDK|JDK|JVM|AGP|IPV|PEP|ES|WCAG|CVE)-' | sort -u | sed 's/^/jira:/' || true
  printf '%s\n' "$rest" | grep -Eo '(^|[[:space:]])#[0-9]+' | tr -d ' #\t' | sort -u | sed 's/^/github:/' || true
  # Existing files, relative to the current directory, the repo root, or absolute (~ expanded)
  set -f   # split on spaces without expanding globs in the prompt text
  for w in $rest; do
    w="${w%[.,;:]}"; w="${w#[\"\'(]}"; w="${w%[\"\')]}"
    case "$w" in \~/*) w="$HOME/${w#\~/}" ;; esac
    case "$w" in */*|*.md|*.txt|*.pdf|*.docx|*.png|*.jpg|*.jpeg|*.json|*.yaml|*.yml) ;; *) continue ;; esac
    if [ -f "$w" ]; then printf 'file:%s/%s\n' "$(cd "$(dirname "$w")" && pwd)" "$(basename "$w")"
    elif [ -f "$root/$w" ]; then printf 'file:%s\n' "$root/$w"; fi
  done | sort -u
  set +f
}

add() {
  local f="$1" src="$2" d base
  [ -f "$src" ] || keel_die "no such file: $src"
  d="$(sdir "$f")"; mkdir -p "$d"
  base="$(basename "$src")"
  [ -e "$d/$base" ] && base="$(date +%Y%m%d%H%M%S)-$base"
  cp "$src" "$d/$base"
  record "$f" file "$src → $(basename "$d")/$base"
  printf '%s\n' "$d/$base"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  refs) refs "$*" ;;
  add)  [ $# -eq 2 ] || keel_die "usage: add <feature> <file>"; add "$1" "$2" ;;
  note) [ $# -ge 3 ] || keel_die "usage: note <feature> <kind> <ref> [status]"; record "$1" "$2" "$3" "${4:-read}"; echo "noted $2 $3" ;;
  dir)  [ $# -eq 1 ] || keel_die "usage: dir <feature>"; sdir "$1" ;;
  *) keel_die "usage: keel-spec.sh refs|add|note|dir ..." ;;
esac
