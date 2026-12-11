#!/usr/bin/env bash
# Shared helpers for Keel scripts. Source this file; don't run it.
# Written for bash 3.2 (the macOS default): no associative arrays, no mapfile.

KEEL_HOME="${KEEL_HOME:-$HOME/.keel}"

keel_die() { echo "keel: $*" >&2; exit 1; }

# Root of the main checkout, even when called from inside a pool worktree.
keel_main_root() {
  local common
  common="$(git rev-parse --git-common-dir 2>/dev/null)" || keel_die "not inside a git repository"
  # older git prints a relative path; make it absolute without --path-format (git 2.31+)
  case "$common" in /*) ;; *) common="$(cd "$common" && pwd)" ;; esac
  # resolve symlinks so the main checkout and its worktrees hash to the same repo id
  (cd "$(dirname "$common")" && pwd -P)
}

keel_hash() {
  if command -v shasum >/dev/null 2>&1; then shasum | cut -c1-12
  else sha1sum | cut -c1-12; fi
}

# Stable id for one clone of a repo: the origin URL (readable, so two repos that share a folder name
# like "android" never collide) plus a hash of the clone's location, so two clones of the same origin
# get separate stores and pools (a worktree belongs to the clone that created it).
keel_repo_id() {
  local url id root h d
  root="$(keel_main_root)"
  h="$(printf '%s' "$root" | keel_hash | cut -c1-8)"
  # A store that already exists for this clone wins, so adding or changing a remote later never
  # orphans its config, features and worktrees. (Symlinked aliases are ignored.)
  for d in "$KEEL_HOME"/repos/*--"$h"; do
    if [ -d "$d" ] && [ ! -L "$d" ]; then basename "$d"; return; fi
  done
  url="$(git config --get remote.origin.url 2>/dev/null)"
  if [ -n "$url" ]; then
    id="$(printf '%s' "$url" \
      | sed -E 's#^[a-zA-Z]+://##; s#^[^@/]+@##; s#\.git$##; s#[:/]+#__#g; s#^_+##' \
      | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_.\n-' '_')"
  else
    id="local-$(basename "$root" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_.\n-' '_')"
  fi
  printf '%s--%s\n' "$id" "$h"
}

keel_store() { printf '%s/repos/%s\n' "$KEEL_HOME" "$(keel_repo_id)"; }

# Read a flat "key: value" line from the repo's config.yaml.
keel_cfg() {
  local key="$1" default="${2:-}" file value
  file="$(keel_store)/config.yaml"
  [ -f "$file" ] || { printf '%s\n' "$default"; return; }
  value="$(sed -n "s/^${key}:[[:space:]]*//p" "$file" | head -1 \
    | sed -E 's/[[:space:]]+#.*$//; s/^"(.*)"$/\1/; s/[[:space:]]+$//')"
  printf '%s\n' "${value:-$default}"
}

keel_require_setup() {
  [ -f "$(keel_store)/config.yaml" ] || keel_die "repo not set up yet; run /k setup"
}
