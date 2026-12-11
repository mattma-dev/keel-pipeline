#!/usr/bin/env bash
# Initialise Keel's external store for the current repository.
# Usage: keel-setup.sh [--force] [--variant <buildVariant>] [--project-dir <dir>]
#   --variant      the build variant the commands use (default debug; e.g. freeDebug with product flavours)
#   --project-dir  the Gradle project's folder inside the repo, when it isn't the repo root (monorepos)
# Writes only to ~/.keel/repos/<repo-id>/. Never writes inside the repository.
set -euo pipefail
. "$(dirname "$0")/keel-lib.sh"

force=0; variant=""; project_dir=""
while [ $# -gt 0 ]; do
  case "$1" in
    --force) force=1; shift ;;
    --variant) variant="${2:-}"; shift 2 ;;
    --project-dir) project_dir="${2:-}"; shift 2 ;;
    *) keel_die "unknown option: $1" ;;
  esac
done

root="$(keel_main_root)"
id="$(keel_repo_id)"
store="$(keel_store)"
tpl="$(cd "$(dirname "$0")/../templates" && pwd)"

mkdir -p "$store"/{context,features,runs,pool,worktrees}

# Base branch: origin's default if known, else the current branch.
base="$(git -C "$root" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
# origin/HEAD can name a branch that doesn't exist (e.g. a fresh bare origin): only trust it if it does
if [ -n "$base" ] && ! git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$base" >/dev/null; then base=""; fi
[ -n "$base" ] || base="$(git -C "$root" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
[ -n "$base" ] || base=main   # detached HEAD or no commits yet: assume main; correct it in config.yaml

# Stack, Gradle project folder and modules. The Gradle project may sit in a subfolder (a monorepo).
stack="generic"; modules=""; settings=""
if [ -z "$project_dir" ]; then
  for f in settings.gradle.kts settings.gradle; do [ -f "$root/$f" ] && project_dir="." && break; done
fi
if [ -z "$project_dir" ]; then   # look one or two levels down, shallowest first
  found="$( { find "$root" -mindepth 2 -maxdepth 3 \( -name settings.gradle.kts -o -name settings.gradle \) \
      -not -path '*/build/*' -not -path '*/node_modules/*' -not -path '*/.git/*' 2>/dev/null || true; } \
    | awk -F/ '{print NF, $0}' | sort -n | head -1 | cut -d' ' -f2-)"
  [ -n "$found" ] && project_dir="$(dirname "${found#"$root"/}")"
fi
project_dir="${project_dir:-.}"
proj="$root/$project_dir"
for f in settings.gradle.kts settings.gradle; do [ -f "$proj/$f" ] && settings="$proj/$f" && break; done
if [ -n "$settings" ]; then
  stack="android"
  modules="$(grep -Eo "['\"]:[A-Za-z0-9_.:-]+['\"]" "$settings" | tr -d "'\"" | sort -u | paste -sd, - || true)"
fi

# Format and lint tasks: use what the build already defines.
# (null-separated, so paths with spaces work)
has() {
  # (find may be cut off once grep -q has its match; that's fine, so its exit status is ignored)
  { find "$proj" -maxdepth 3 \( -name '*.gradle' -o -name '*.gradle.kts' -o -name 'libs.versions.toml' \) \
      -not -path '*/build/*' -print0 2>/dev/null || true; } | xargs -0 grep -qi -- "$1" 2>/dev/null
}
# Product flavours change every task name (testFreeDebugUnitTest…): without --variant, setup flags them.
flavors="no"; has 'productFlavors' && flavors="yes"
variant="${variant:-debug}"
V="$(printf '%s' "$variant" | awk '{print toupper(substr($0,1,1)) substr($0,2)}')"
format_cmd=""; lint_cmd="./gradlew lint$V"
if has spotless; then format_cmd="./gradlew spotlessApply"; fi
if has ktlint && [ -z "$format_cmd" ]; then format_cmd="./gradlew ktlintFormat"; fi
if has detekt; then lint_cmd="./gradlew detekt lint$V"; fi
build_cmd="./gradlew assemble$V"
baseline_cmd="$build_cmd"
test_cmd="./gradlew test${V}UnitTest"
install_cmd="./gradlew install$V"
# Screenshot testing, for the UI check on tasks that change the UI.
shot_tool="none"; shot_record=""; shot_verify=""
if has roborazzi; then shot_tool="roborazzi"; shot_record="./gradlew recordRoborazzi$V"; shot_verify="./gradlew verifyRoborazzi$V"
elif has paparazzi; then shot_tool="paparazzi"; shot_record="./gradlew recordPaparazzi$V"; shot_verify="./gradlew verifyPaparazzi$V"
elif has 'compose.screenshot'; then shot_tool="compose-preview"; shot_record="./gradlew update${V}ScreenshotTest"; shot_verify="./gradlew validate${V}ScreenshotTest"
fi
# The app's id, for launching it on a device or emulator.
app_id=""
for f in "$proj"/app/build.gradle.kts "$proj"/app/build.gradle; do
  [ -f "$f" ] || continue
  app_id="$(sed -nE 's/^(.*[^[:alnum:]_])?applicationId[[:space:]]*=?[[:space:]]*["'"'"']([^"'"'"']+)["'"'"'].*/\2/p' "$f" | head -1)"
  [ -n "$app_id" ] && break
done
# Git-ignored files a build needs, copied into every pool worktree (paths relative to the repo root).
copy_ignored=""
for f in local.properties secrets.properties keystore.properties local.defaults.properties \
         app/google-services.json google-services.json app/src/debug/google-services.json .env; do
  [ -f "$proj/$f" ] || continue
  rel="$f"; [ "$project_dir" = "." ] || rel="$project_dir/$f"
  git -C "$root" check-ignore -q "$rel" && copy_ignored="$copy_ignored${copy_ignored:+ }$rel"
done
if [ "$stack" != "android" ]; then
  format_cmd=""; lint_cmd=""; build_cmd=""; test_cmd=""; install_cmd=""; baseline_cmd=""; shot_tool="none"; shot_record=""; shot_verify=""
fi

# Fill {{PLACEHOLDERS}} literally (values may contain #, &, spaces or slashes), into a temp file first,
# so a failure never leaves a half-written file behind.
render() {   # render <template> <destination>
  local tmp; tmp="$(mktemp)"
  K_REPO_ID="$id" K_MAIN_ROOT="$root" K_BASE_BRANCH="$base" K_STACK="$stack" K_MODULES="$modules" \
  K_FORMAT_CMD="$format_cmd" K_LINT_CMD="$lint_cmd" K_BUILD_CMD="$build_cmd" K_TEST_CMD="$test_cmd" \
  K_SHOT_TOOL="$shot_tool" K_SHOT_RECORD="$shot_record" K_SHOT_VERIFY="$shot_verify" K_APP_ID="$app_id" \
  K_PROJECT_DIR="$project_dir" K_VARIANT="$variant" K_FLAVORS="$flavors" K_COPY_IGNORED="$copy_ignored" \
  K_INSTALL_CMD="$install_cmd" K_BASELINE_CMD="$baseline_cmd" \
  K_BRANCH_PREFIX="keel" K_PLUGIN_ROOT="$plugin_root" \
  awk '{
    out = ""; line = $0
    while ((i = index(line, "{{")) > 0 && (j = index(substr(line, i + 2), "}}")) > 0) {
      key = substr(line, i + 2, j - 1)
      out = out substr(line, 1, i - 1) ENVIRON["K_" key]
      line = substr(line, i + j + 3)
    }
    print out line
  }' "$1" > "$tmp" && mv "$tmp" "$2"
}
plugin_root="$(cd "$(dirname "$0")/.." && pwd)"

# Keys you tune by hand: --force regenerates detected values (modules, commands, tools) but keeps these.
keep_keys="pool_size lease_ttl_minutes warmup_cmd baseline_cmd device_serial copy_ignored ui_device_check \
  context_max_age_days context_max_changed_lines price_opus price_sonnet price_haiku price_haiku_long price_fable \
  pr_max_lines pr_max_tasks branch_prefix open_prs allow_git_push ci_fix_cycles build_fix_cycles \
  model_design model_fix"
restore_keys() {   # restore_keys <old config> <new config>
  local k line kept=""
  for k in $keep_keys; do
    line="$(grep -m1 "^$k:" "$1" 2>/dev/null || true)"; [ -n "$line" ] || continue
    [ -n "$(printf '%s' "${line#*:}" | tr -d '[:space:]')" ] || continue   # an empty value takes the new default
    grep -q "^$k:" "$2" || continue
    K_KEY="$k" K_LINE="$line" awk 'BEGIN{d=0} !d && index($0, ENVIRON["K_KEY"] ":") == 1 {print ENVIRON["K_LINE"]; d=1; next} {print}' \
      "$2" > "$2.tmp" && mv "$2.tmp" "$2"
    kept="$kept $k"
  done
  [ -z "$kept" ] || echo "kept your values for:$kept"
}
if [ ! -f "$store/config.yaml" ] || [ "$force" = 1 ]; then
  old_cfg=""
  if [ -f "$store/config.yaml" ]; then old_cfg="$(mktemp)"; cp "$store/config.yaml" "$old_cfg"; fi
  render "$tpl/config.yaml" "$store/config.yaml"; echo "wrote $store/config.yaml"
  if [ -n "$old_cfg" ]; then restore_keys "$old_cfg" "$store/config.yaml"; rm -f "$old_cfg"; fi
else
  echo "kept existing $store/config.yaml (use --force to regenerate)"
fi
if [ ! -f "$store/constitution.md" ]; then
  render "$tpl/constitution.md" "$store/constitution.md"; echo "wrote $store/constitution.md"
else
  echo "kept existing $store/constitution.md"
fi
# Recommended permissions, with this install's plugin path filled in. Keel never edits your settings.
render "$tpl/permissions.json" "$store/permissions.json"
[ -f "$store/context/index.md" ] || printf '# Context index\n\n| File | Keywords | Updated |\n| --- | --- | --- |\n' > "$store/context/index.md"

echo "repo_id=$id"
echo "store=$store"
echo "stack=$stack"
echo "base_branch=$base"
echo "modules=$modules"
echo "screenshot_tool=$shot_tool"
echo "app_id=$app_id"
echo "project_dir=$project_dir"
echo "variant=$variant"
echo "product_flavors=$flavors"
echo "copy_ignored=$copy_ignored"
echo "permissions=$store/permissions.json"
