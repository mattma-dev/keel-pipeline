#!/usr/bin/env bash
# shellcheck disable=SC2034  # rc and out are read inside check's eval strings
# End-to-end test of the one-worktree-per-feature flow: feature state, pooled leases, check-then-commit,
# release and resume, refresh from the base branch, push, and the path guard. Runs against a throwaway
# git repo with a local bare "origin". No Gradle needed.
# Run: bash tests/keel-flow.test.sh
set -uo pipefail

K="$(cd "$(dirname "$0")/../scripts" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export KEEL_HOME="$T/home/.keel" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

pass=0 fail=0
ok()  { pass=$((pass+1)); echo "  ok   $1"; }
bad() { fail=$((fail+1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

pool()   { bash "$K/keel-pool.sh" "$@"; }
branch() { bash "$K/keel-branch.sh" "$@"; }
state()  { bash "$K/keel-state.sh" "$@"; }
work()   { echo "$3" > "$1/$2"; }                       # simulate a builder's uncommitted change
main_commit() { echo "$2" > "$T/app/$1"; git -C "$T/app" add -A; git -C "$T/app" commit -qm "main: $1"; git -C "$T/app" push -q origin main 2>/dev/null; }

# --- fixture: a tiny Android-shaped repo with an origin
git init -q --bare "$T/origin.git"
git init -q -b main "$T/app"; cd "$T/app" || exit 1
printf 'include(":app")\n' > settings.gradle.kts
printf 'sdk.dir=/x\n' > local.properties
printf 'local.properties\nbuild/\n' > .gitignore
mkdir -p app gradle docs
printf 'android {\n    defaultConfig {\n        applicationId = "com.example.journal"\n    }\n}\n' > app/build.gradle.kts
printf '[plugins]\nroborazzi = { id = "io.github.takahirom.roborazzi", version = "1.0" }\n' > gradle/libs.versions.toml
printf '# Login spec\nUsers sign in with a fingerprint.\n' > docs/login-spec.md
git add -A && git commit -qm init
git remote add origin "$T/origin.git" && git push -q origin main 2>/dev/null && git remote set-head origin main
bash "$K/keel-setup.sh" >/dev/null
STORE="$(bash -c ". '$K/keel-lib.sh'; keel_store")"
sed -i.bak 's/^warmup_cmd:.*/warmup_cmd: true/; s/^baseline_cmd:.*/baseline_cmd:/' "$STORE/config.yaml"   # the fixture has no Gradle
setttl() { sed -i.bak "s/^lease_ttl_minutes:.*/lease_ttl_minutes: $1/" "$STORE/config.yaml"; }

echo "Setup and feature state"
check "setup writes nothing into the repo" '[ -z "$(git status --porcelain)" ]'
check "new feature is created" '[ "$(state new journal)" = journal ]'
state new crash-fix >/dev/null; state new settings >/dev/null
state new journal >/dev/null 2>&1; rc=$?
check "a duplicate feature name is refused" '[ $rc != 0 ]'
check "list shows every active feature" '[ "$(state list | grep -cE "^(journal|crash-fix|settings) ")" = 3 ]'
state current >/dev/null 2>&1; rc=$?
check "there is no global current feature" '[ $rc != 0 ]'
check "feature branch is keel/journal" '[ "$(branch name journal)" = keel/journal ]'
check "setup detects the screenshot tool" 'grep -q "^screenshot_tool: roborazzi$" "$STORE/config.yaml" && grep -q "^screenshot_verify_cmd: ./gradlew verifyRoborazziDebug$" "$STORE/config.yaml"'
check "setup finds the app id for device launches" 'grep -q "^app_id: com.example.journal$" "$STORE/config.yaml"'

echo "A spec in any form"
out="$(bash "$K/keel-spec.sh" refs "Build PROJ-412 per docs/login-spec.md and https://www.figma.com/design/abc/Login, see #42; strings are UTF-8")"
check "finds a Jira key" 'echo "$out" | grep -qx "jira:PROJ-412"'
check "ignores acronyms that look like keys" '! echo "$out" | grep -q "UTF-8"'
check "finds a GitHub issue number" 'echo "$out" | grep -qx "github:42"'
check "classifies a Figma link" 'echo "$out" | grep -qx "figma:https://www.figma.com/design/abc/Login"'
check "finds a file in the repo" 'echo "$out" | grep -qx "file:$T/app/docs/login-spec.md"'
copied="$(bash "$K/keel-spec.sh" add journal docs/login-spec.md)"
check "a spec file is copied into the feature, not moved" '[ -f "$copied" ] && [ -f docs/login-spec.md ] && [ -z "$(git status --porcelain)" ]'
bash "$K/keel-spec.sh" note journal jira PROJ-412 unreadable >/dev/null
check "every source is recorded with when it was read" 'grep -q "| file | docs/login-spec.md" "$(bash "$K/keel-spec.sh" dir journal)/sources.md" && grep -q "| jira | PROJ-412 | 20.* | unreadable |" "$(bash "$K/keel-spec.sh" dir journal)/sources.md"'

echo "One worktree per feature, tasks committed in order"
WJ="$(pool lease keel/journal)"
check "lease checks out the feature branch" '[ "$(git -C "$WJ" symbolic-ref --short HEAD)" = keel/journal ]'
check "local.properties is copied, not committed" '[ -f "$WJ/local.properties" ] && [ -z "$(git -C "$WJ" status --porcelain)" ]'
check "leasing the same feature again returns the same worktree" '[ "$(pool lease keel/journal)" = "$WJ" ]'
check "where finds the feature worktree" '[ "$(pool where keel/journal)" = "$WJ" ]'
(cd "$WJ" && branch detect) > "$T/detected"
check "detect reads the feature from the worktree's branch" '[ "$(cat "$T/detected")" = journal ]'
(cd "$T/app" && branch detect) >/dev/null 2>&1; rc=$?
check "detect finds nothing in the main checkout" '[ $rc != 0 ]'
work "$WJ" dao.kt t1
S1="$(branch commit "$WJ" t1 "Journal DAO")"
check "a checked task is committed as '<id>: <title>'" '[ "$(git -C "$WJ" log -1 --format=%s "$S1")" = "t1: Journal DAO" ]'
branch commit "$WJ" t2 "Nothing yet" >/dev/null 2>&1; rc=$?
check "committing with no changes exits 4" '[ $rc = 4 ]'
echo 0 > "$STORE/pool/$(basename "$WJ").lock/leased_at"
pool touch "$WJ" >/dev/null
check "touch refreshes the lease" '[ "$(( $(date +%s) - $(cat "$STORE/pool/$(basename "$WJ").lock/leased_at") ))" -lt 5 ]'
work "$WJ" screen.kt t2; branch commit "$WJ" t2 "Journal screen" >/dev/null
check "commits lists the tasks in order" '[ "$(branch commits journal | sed "s/^[0-9a-f]* //" | tr "\n" "|")" = "t1: Journal DAO|t2: Journal screen|" ]'

echo "Several features at once, pool of two"
WC="$(pool lease keel/crash-fix)"
check "a second feature gets its own worktree" '[ -n "$WC" ] && [ "$WC" != "$WJ" ]'
out="$(pool lease keel/settings 2>&1 >/dev/null)"; rc=$?
check "a third feature is deferred with exit 75" '[ $rc = 75 ]'
check "the message names the busy features" 'echo "$out" | grep -q "keel/journal" && echo "$out" | grep -q "keel/crash-fix"'
pool release "$WJ" >/dev/null
check "release once committed frees the worktree" '! pool where keel/journal >/dev/null'
check "the commits survive the release" '[ "$(git -C "$T/app" rev-list --count main..keel/journal)" = 2 ]'
WS="$(pool lease keel/settings)"
check "the waiting feature starts once a worktree frees" '[ "$WS" = "$WJ" ] && [ "$(git -C "$WS" symbolic-ref --short HEAD)" = keel/settings ]'
check "a reused worktree starts clean from the base" '[ ! -f "$WS/dao.kt" ]'
check "base branch untouched" '[ "$(git rev-list --count main)" = 1 ]'
check "main checkout still clean" '[ -z "$(git status --porcelain)" ]'

echo "Uncommitted work is never lost"
work "$WC" fix.kt wip
pool release "$WC" >/dev/null 2>&1; rc=$?
check "release refuses a worktree with uncommitted work (exit 3)" '[ $rc = 3 ] && [ -f "$WC/fix.kt" ]'
check "the feature resumes in the same worktree, work intact" '[ "$(pool lease keel/crash-fix)" = "$WC" ] && [ -f "$WC/fix.kt" ]'
setttl 0; pool reclaim >/dev/null 2>&1
check "an idle lease with work is reported, not reclaimed" '[ "$(pool where keel/crash-fix)" = "$WC" ] && [ -f "$WC/fix.kt" ]'
out="$(pool rescue "$WC")"
check "rescue commits the work to a keel/rescue branch" 'echo "$out" | grep -q "keel/rescue/" && [ -z "$(git -C "$WC" status --porcelain)" ]'
pool reclaim >/dev/null 2>&1
check "an idle clean lease is reclaimed" '! pool where keel/crash-fix >/dev/null 2>&1'
setttl 120
pool release "$WS" >/dev/null

echo "Refresh from the base branch"
main_commit other.kt "landed meanwhile"
WJ="$(pool lease keel/journal)"
out="$(branch refresh "$WJ")"
check "an unpushed branch is rebased onto the new base" 'echo "$out" | grep -q "^rebased" && [ -f "$WJ/other.kt" ] && [ "$(git -C "$WJ" rev-list --merges --count origin/main..HEAD)" = 0 ]'
check "the task commits are kept on top" '[ "$(git -C "$WJ" rev-list --count origin/main..HEAD)" = 2 ]'
out="$(branch refresh "$WJ")"
check "refresh again is a no-op" 'echo "$out" | grep -q "up to date"'
branch push journal >/dev/null 2>&1; rc=$?
check "push is refused until it's approved" '[ $rc != 0 ] && ! git -C "$T/origin.git" rev-parse --verify --quiet refs/heads/keel/journal >/dev/null'
state set journal push approved
branch push journal >/dev/null
check "push sends the feature branch to origin" 'git -C "$T/origin.git" rev-parse --verify --quiet refs/heads/keel/journal >/dev/null'
check "push never touches the base branch on origin" '[ "$(git -C "$T/origin.git" rev-list --count main)" = 2 ]'
main_commit another.kt "landed after the push"
out="$(branch refresh "$WJ")"
check "a pushed branch gets a merge, never a rewrite" 'echo "$out" | grep -q "^merged" && git -C "$WJ" merge-base --is-ancestor origin/keel/journal HEAD'
work "$WJ" dao.kt "feature edit"; branch commit "$WJ" t3 "Edit DAO" >/dev/null
main_commit dao.kt "conflicting edit on main"
branch refresh "$WJ" >/dev/null 2>&1; rc=$?
check "a conflict exits 2 and is aborted cleanly" '[ $rc = 2 ] && [ -z "$(git -C "$WJ" status --porcelain)" ] && [ "$(git -C "$WJ" cat-file -p HEAD:dao.kt)" = "feature edit" ]'
pool release "$WJ" >/dev/null

echo "Saved research expires"
C="$STORE/context/journal.md"
printf '# Journal module\nUses Room.\n' > "$C"
bash "$K/keel-context.sh" stamp "$C" app >/dev/null
check "stamp records the time, commit and paths" '[ "$(sed -n 1p "$C")" = "---" ] && grep -q "^updated: 20" "$C" && grep -q "^commit: $(git rev-parse origin/main)" "$C" && grep -q "^paths: app$" "$C"'
check "stamp keeps the body" 'grep -q "^Uses Room.$" "$C"'
bash "$K/keel-context.sh" stamp "$C" app >/dev/null
check "restamping replaces the front matter, not adds to it" '[ "$(grep -c "^updated: " "$C")" = 1 ] && [ "$(grep -c "^Uses Room.$" "$C")" = 1 ]'
check "fresh research is trusted" 'bash "$K/keel-context.sh" check "$C" >/dev/null'
sed -i.bak "s/^updated_epoch: .*/updated_epoch: $(( $(date +%s) - 100*86400 ))/" "$C"
out="$(bash "$K/keel-context.sh" check "$C")"; rc=$?
check "research older than 90 days is stale" '[ $rc = 1 ] && echo "$out" | grep -q "100 days old"'
bash "$K/keel-context.sh" stamp "$C" app >/dev/null
mkdir -p "$T/app/app"; seq 1 400 > "$T/app/app/big.kt"; git -C "$T/app" add -A; git -C "$T/app" commit -qm "big change"; git -C "$T/app" push -q origin main 2>/dev/null
out="$(bash "$K/keel-context.sh" check "$C")"; rc=$?
check "research is stale once its code changed a lot" '[ $rc = 1 ] && echo "$out" | grep -q "400 lines changed in app"'
O="$STORE/context/other.md"; printf '# Other\n' > "$O"; bash "$K/keel-context.sh" stamp "$O" core >/dev/null
check "changes elsewhere don't expire it" 'bash "$K/keel-context.sh" check "$O" >/dev/null'
printf '# Old notes\n' > "$STORE/context/legacy.md"
out="$(bash "$K/keel-context.sh" check-all)"
check "an unstamped file is stale" 'echo "$out" | grep -q "^legacy.md stale: no timestamp"'
check "check-all skips the index" '! echo "$out" | grep -q "^index.md"'

echo "Path guard"
G="$K/keel-guard.sh"
guard() { printf '{"tool_name":"Edit","agent_id":"%s","agent_type":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" "$3" | bash "$G" >/dev/null 2>&1; echo $?; }
WG="$(pool lease keel/journal)"; WH="$(pool lease keel/settings)"
check "edits unrelated to Keel pass through" '[ "$(guard "" "" "/tmp/elsewhere.txt")" = 0 ]'
check "builder editing the main checkout is blocked" '[ "$(guard a1 keel:builder "$T/app/x.kt")" = 2 ]'
check "builder's first edit binds it to its worktree" '[ "$(guard a1 keel:builder "$WG/x.kt")" = 0 ]'
check "same builder can't edit another feature worktree" '[ "$(guard a1 keel:builder "$WH/x.kt")" = 2 ]'
check "the test writer waits for rebind" '[ "$(guard a2 keel:test-writer "$WG/t.kt")" = 2 ]'
pool rebind "$WG" >/dev/null
check "after rebind, the test writer can edit it" '[ "$(guard a2 keel:test-writer "$WG/t.kt")" = 0 ]'
check "the main session can't edit pool worktrees" '[ "$(guard "" "" "$WH/x.kt")" = 2 ]'
pool release "$WH" >/dev/null
check "nobody edits an unleased worktree" '[ "$(guard a3 keel:builder "$WH/x.kt")" = 2 ]'
pool release "$WG" >/dev/null

echo "Parallel subtasks in one worktree"
WP="$(pool lease keel/journal)"
pool parallel "$WP" on >/dev/null
check "two parallel builders can edit different files" '[ "$(guard p1 keel:builder "$WP/Dao.kt")" = 0 ] && [ "$(guard p2 keel:builder "$WP/Screen.kt")" = 0 ]'
check "a builder can't edit a file another builder claimed" '[ "$(guard p2 keel:builder "$WP/Dao.kt")" = 2 ] && [ "$(guard p1 keel:builder "$WP/Screen.kt")" = 2 ]'
check "a builder keeps editing its own files" '[ "$(guard p1 keel:builder "$WP/Dao.kt")" = 0 ]'
check "the main session still can't edit it" '[ "$(guard "" "" "$WP/Other.kt")" = 2 ]'
pool parallel "$WP" off >/dev/null
check "after parallel mode, one agent at a time again" '[ "$(guard p3 keel:test-writer "$WP/DaoTest.kt")" = 0 ] && [ "$(guard p1 keel:builder "$WP/Dao.kt")" = 2 ]'
pool release "$WP" >/dev/null

echo "Lessons"
L1="$(bash "$K/keel-lessons.sh" propose journal build_fail:t2 constitution "Inject dispatchers through DispatcherProvider; never use Dispatchers.IO directly")"
check "a lesson is proposed with an id" '[ "$L1" = L1 ]'
check "the same lesson isn't proposed twice" '[ "$(bash "$K/keel-lessons.sh" propose journal review:t3 constitution "Inject dispatchers through DispatcherProvider; never use Dispatchers.IO directly")" = L1 ]'
L2="$(bash "$K/keel-lessons.sh" propose journal review:t1 context:journal.md "Journal entries are sorted newest first in the DAO, not in the UI")"
L3="$(bash "$K/keel-lessons.sh" propose journal ci constitution "Run the screenshot verify task before pushing")"
check "nothing is applied before approval" '! grep -q "DispatcherProvider" "$STORE/constitution.md"'
bash "$K/keel-lessons.sh" apply journal "$L1" >/dev/null; bash "$K/keel-lessons.sh" apply journal "$L2" >/dev/null; bash "$K/keel-lessons.sh" reject journal "$L3" >/dev/null
check "an approved lesson lands in the constitution" 'grep -q "^## Lessons learned" "$STORE/constitution.md" && grep -q "^- Inject dispatchers through DispatcherProvider.*(journal, 20" "$STORE/constitution.md"'
check "a module lesson lands in its context file" 'grep -q "^- Journal entries are sorted newest first" "$STORE/context/journal.md"'
check "a rejected lesson is never applied" '! grep -q "screenshot verify" "$STORE/constitution.md" && bash "$K/keel-lessons.sh" list journal rejected | grep -q "^L3"'

echo "Permissions"
check "setup writes the recommended permissions with the plugin path" 'grep -q "\"Bash(bash $(cd "$K/.." && pwd)/scripts/\*)\"" "$STORE/permissions.json" && grep -q "\"Bash(git push \*)\"" "$STORE/permissions.json"'

echo "Large features as stacked PRs"
state new big >/dev/null
WB="$(pool lease keel/big)"
for t in t1 t2 t3 t4; do work "$WB" "$t.kt" "$t"; branch commit "$WB" "$t" "Task $t" >/dev/null; done
bash "$K/keel-stack.sh" plan big "s1:t1,t2 s2:t3 s3:t4" >/dev/null
bash "$K/keel-stack.sh" cut big >/dev/null
check "cut makes one branch per slice at its last task" '[ "$(git log -1 --format=%s keel/big--s1)" = "t2: Task t2" ] && [ "$(git log -1 --format=%s keel/big--s2)" = "t3: Task t3" ] && [ "$(git rev-parse keel/big--s3)" = "$(git rev-parse keel/big)" ]'
check "each slice holds only its own commits on top of the one below" '[ "$(git rev-list --count keel/big--s1..keel/big--s2)" = 1 ] && [ "$(git rev-list --count origin/main..keel/big--s1)" = 2 ]'
git -C "$WB" checkout -q keel/big--s1; work "$WB" t1.kt "t1 fixed"; branch commit "$WB" "s1 review" "Fix t1" >/dev/null; git -C "$WB" checkout -q --detach
bash "$K/keel-stack.sh" restack big "$WB" >/dev/null 2>"$T/rs.err" || cat "$T/rs.err"
check "a fix on a lower slice is carried up the stack" '[ "$(git show keel/big--s3:t1.kt)" = "t1 fixed" ] && [ "$(git rev-parse keel/big)" = "$(git rev-parse keel/big--s3)" ]'
check "slices stay in order after the restack" '[ "$(git rev-list --count keel/big--s1..keel/big--s2)" = 1 ] && [ "$(git rev-list --count keel/big--s2..keel/big--s3)" = 1 ]'
bash "$K/keel-stack.sh" push big >/dev/null 2>&1; rc=$?
check "the stack isn't pushed before approval" '[ $rc != 0 ]'
state set big push approved
bash "$K/keel-stack.sh" push big >/dev/null
check "every slice is pushed" '[ "$(git -C "$T/origin.git" for-each-ref --format=x refs/heads/keel/big--s* | wc -l | tr -d " ")" = 3 ]'
git checkout -q main && git merge -q --squash keel/big--s1 >/dev/null 2>&1 && git commit -qm "Slice 1 (#101)" && git push -q origin main 2>/dev/null
bash "$K/keel-stack.sh" mark-merged big s1 >/dev/null
bash "$K/keel-stack.sh" restack big "$WB" >/dev/null
check "after a squash merge, the next slice sits on the base with only its own commit" '[ "$(git rev-list --count origin/main..keel/big--s2)" = 1 ] && [ "$(git log -1 --format=%s keel/big--s2)" = "t3: Task t3" ]'
out="$(bash "$K/keel-stack.sh" push big)"
check "rewritten slices are pushed with a lease" 'echo "$out" | grep -q "keel/big--s2 (restacked, with lease)" && [ "$(git -C "$T/origin.git" rev-parse keel/big--s2)" = "$(git rev-parse keel/big--s2)" ]'
git -C "$WB" checkout -q keel/big; work "$WB" stray.kt x; branch commit "$WB" t4 "Stray on the feature branch" >/dev/null; git -C "$WB" checkout -q --detach
bash "$K/keel-stack.sh" restack big "$WB" >/dev/null 2>&1; rc=$?
check "restack refuses commits that aren't on a slice branch" '[ $rc != 0 ]'
pool release "$WB" >/dev/null

echo "Safety: stacked pushes and restacks"
state new stk >/dev/null
WK="$(pool lease keel/stk)"
check "a new feature branch tracks nothing, so a bare push can't reach the base" '! git rev-parse --verify --quiet "keel/stk@{upstream}" >/dev/null 2>&1'
for t in t1 t2 t3; do work "$WK" "s-$t.kt" "$t"; branch commit "$WK" "$t" "Stack $t" >/dev/null; done
bash "$K/keel-stack.sh" plan stk "s1:t1 s2:t2 s3:t3" >/dev/null; bash "$K/keel-stack.sh" cut stk >/dev/null
git -C "$WK" checkout -q --detach
state set stk push approved; bash "$K/keel-stack.sh" push stk >/dev/null
git clone -q "$T/origin.git" "$T/reviewer" 2>/dev/null && git -C "$T/reviewer" checkout -q keel/stk--s2 && echo suggestion > "$T/reviewer/s-t2.kt" \
  && git -C "$T/reviewer" commit -qam "Apply suggestion from review" && git -C "$T/reviewer" push -q origin keel/stk--s2 2>/dev/null
main_commit unrelated.kt "moves the base"
bash "$K/keel-stack.sh" restack stk "$WK" >/dev/null
bash "$K/keel-stack.sh" push stk >"$T/push.out" 2>&1; rc=$?
rlog="$(git -C "$T/origin.git" log --format=%s keel/stk--s2)"
check "a push that would drop someone else's commit is refused" '[ $rc = 2 ] && echo "$rlog" | grep -q "Apply suggestion from review"'
before="$(git rev-parse keel/stk--s1 keel/stk--s2 keel/stk--s3 | tr "\n" " ")$(state get stk slice.s1.tip)"
main_commit s-t2.kt "conflicting change on main"
bash "$K/keel-stack.sh" restack stk "$WK" >/dev/null 2>&1; rc=$?
after="$(git rev-parse keel/stk--s1 keel/stk--s2 keel/stk--s3 | tr "\n" " ")$(state get stk slice.s1.tip)"
check "a restack conflict changes nothing" '[ $rc = 2 ] && [ "$before" = "$after" ] && [ -z "$(git for-each-ref "refs/heads/keel-tmp/*")" ]'
git revert --no-edit HEAD >/dev/null && git push -q origin main 2>/dev/null
bash "$K/keel-stack.sh" restack stk "$WK" >/dev/null
check "after resolving, a restack brings in no base commits" '[ "$(git log --format=%s origin/main..keel/stk--s1)" = "t1: Stack t1" ]'
git checkout -q keel/stk--s3
bash "$K/keel-stack.sh" restack stk "$WK" >/dev/null 2>&1; rc=$?
check "restack refuses while a slice is checked out elsewhere, before changing anything" '[ $rc != 0 ] && [ "$(git rev-parse keel/stk)" = "$(git rev-parse keel/stk--s3)" ]'
git checkout -q main
git config remote.origin.push "+refs/heads/*:refs/heads/main"
state set journal push approved; branch push journal >/dev/null 2>&1
check "a push mapping can't redirect Keel's push onto the base" '[ "$(git -C "$T/origin.git" log -1 --format=%s main)" = "$(git log -1 --format=%s origin/main)" ]'
git config --unset remote.origin.push
pool release "$WK" >/dev/null

echo "Safety: rescue, reclaim and leases"
WR="$(pool lease keel/journal)"
work "$WR" wip.kt "half done"; pool rescue "$WR" >/dev/null
check "after a rescue the worktree is back on the feature branch" '[ "$(git -C "$WR" symbolic-ref --short HEAD)" = keel/journal ]'
work "$WR" next.kt "next task"; branch commit "$WR" t9 "Next" >/dev/null
check "the next commit lands on the feature branch, not the rescue branch" '[ "$(git log -1 --format=%s keel/journal)" = "t9: Next" ]'
git -C "$WR" checkout -q -b keel/rescue/manual-test; pool release "$WR" >/dev/null 2>&1 || true
check "commit refuses to run on a rescue branch" '! (work "$WR" x.kt x; branch commit "$WR" t10 "Wrong branch" >/dev/null 2>&1)'
git -C "$WR" checkout -q -- . 2>/dev/null; git -C "$WR" clean -qfd 2>/dev/null; git -C "$WR" checkout -q --detach; git branch -q -D keel/rescue/manual-test
pool release "$WR" >/dev/null 2>&1 || true
WR="$(pool lease keel/journal)"; git -C "$WR" checkout -q --detach
check "resuming a lease puts the worktree back on its branch" '[ "$(pool lease keel/journal 2>/dev/null)" = "$WR" ] && [ "$(git -C "$WR" symbolic-ref --short HEAD)" = keel/journal ]'
check "touch confirms the worktree still belongs to the feature" 'pool touch "$WR" keel/journal >/dev/null && ! pool touch "$WR" keel/other >/dev/null 2>&1'
rm -f "$STORE/pool/$(basename "$WR").lock/leased_at"; setttl 1
pool reclaim >/dev/null 2>&1
check "a lease still being created is never reclaimed" '[ "$(pool where keel/journal)" = "$WR" ]'
setttl 120; pool touch "$WR" >/dev/null; pool release "$WR" >/dev/null

echo "Safety: guards"
WG="$(pool lease keel/journal)"
gi() { printf '{"tool_name":"Edit","cwd":"%s","agent_id":"%s","agent_type":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" "$3" "$4" | bash "$K/keel-guard.sh" >/dev/null 2>&1; echo $?; }
check "a builder can't escape its worktree with .." '[ "$(gi "$WG" g1 keel:builder "$WG/../../../../app/escape.kt")" = 2 ] && [ ! -f "$T/app/escape.kt" ]'
check "the main session can't sneak in with //" '[ "$(gi "$T/app" "" "" "$(dirname "$KEEL_HOME")//.keel//repos/$(basename "$STORE")/worktrees/$(basename "$WG")/b.kt")" = 2 ]'
mkdir -p "$T/otherproj"
check "another project's own agent named builder isn't blocked" '[ "$(gi "$T/otherproj" o1 builder "$T/otherproj/src/x.kt")" = 0 ]'
bg() { printf '{"tool_name":"Bash","cwd":"%s","agent_id":"%s","agent_type":"%s","tool_input":{"command":"%s"}}' "$1" "$2" "$3" "$4" | bash "$K/keel-bash-guard.sh" >/dev/null 2>&1; echo $?; }
check "git push is refused in a Keel repo" '[ "$(bg "$T/app" "" "" "git push origin keel/journal")" = 2 ]'
check "git -C <dir> push is refused too" '[ "$(bg "$T/app" "" "" "git -C $WG push --force origin HEAD:main")" = 2 ]'
check "a push hidden after a newline is refused" '[ "$(bg "$T/app" "" "" "echo hi\\ngit push")" = 2 ]'
check "Keel's own push script is allowed" '[ "$(bg "$T/app" "" "" "bash /x/scripts/keel-branch.sh push journal")" = 0 ]'
check "gh pr merge is refused" '[ "$(bg "$T/app" "" "" "gh pr merge 12 --squash")" = 2 ]'
check "outside a Keel repo, pushes are left alone" '[ "$(bg "$T/otherproj" "" "" "git push")" = 0 ]'
check "a builder can't commit or switch branches" '[ "$(bg "$WG" g2 keel:builder "cd $WG && git commit -am x")" = 2 ] && [ "$(bg "$WG" g2 keel:builder "git -C $WG checkout main")" = 2 ]'
check "read-only git is fine for a builder" '[ "$(bg "$WG" g2 keel:builder "cd $WG && git status && git diff HEAD")" = 0 ]'
pool parallel "$WG" on >/dev/null
check "parallel builders can't write files from the shell" '[ "$(bg "$WG" g3 keel:builder "sed -i s/a/b/ $WG/Dao.kt")" = 2 ] && [ "$(bg "$WG" g3 keel:builder "echo x > $WG/Dao.kt")" = 2 ]'
check "parallel builders can still read and discard output" '[ "$(bg "$WG" g3 keel:builder "grep -r Dao $WG > /dev/null 2>&1")" = 0 ]'
pool parallel "$WG" off >/dev/null; pool release "$WG" >/dev/null

echo "Safety: plan approval"
printf '# Plan\n- t1\n' > "$(state dir journal)/plan.md"
state approve-plan journal >/dev/null
check "an approved plan is ok to build" 'state plan-ok journal >/dev/null'
printf -- '- t2 added later\n' >> "$(state dir journal)/plan.md"
check "a plan changed after approval can't be built" '! state plan-ok journal >/dev/null 2>&1'
state reset-plan journal >/dev/null
check "re-planning resets the approval" '[ "$(state get journal gate1)" = pending ]'

echo "Round 2: flows"
out="$(bash "$K/keel-spec.sh" refs "Build PROJ-412 per docs/login-spec.md")"; rc=$?
check "spec references are found when the text has no link" '[ $rc = 0 ] && echo "$out" | grep -qx "jira:PROJ-412" && echo "$out" | grep -q "^file:.*login-spec.md$"'
git clone -q -b main "$T/origin.git" "$T/app2" 2>/dev/null
S2="$(cd "$T/app2" && bash -c ". '$K/keel-lib.sh'; keel_store")"
check "two clones of the same origin get separate stores and pools" '[ "$S2" != "$STORE" ]'
git checkout -q -b keel/busy && git checkout -q main && state new busy >/dev/null
git checkout -q keel/busy
out="$(pool lease keel/busy 2>&1)"; rc=$?
check "leasing a branch that's checked out elsewhere says so and leaks nothing" '[ $rc != 0 ] && echo "$out" | grep -q "checked out in another worktree" && ! pool where keel/busy >/dev/null'
git checkout -q main
bash "$K/keel-log.sh" event journal review finding "note=a, b
c	\"q\""
check "the run log stays valid JSON with newlines, tabs and quotes" 'python3 -c "import json,sys; [json.loads(l) for l in open(sys.argv[1])]" "$STORE/runs/journal.jsonl"'
bash "$K/keel-lessons.sh" propose journal x "context:../../evil.md" "Bad target" >/dev/null 2>&1; rc=$?
check "a lesson can't target a file outside the knowledge base" '[ $rc != 0 ]'
check "a short rule isn't mistaken for one already in the constitution" '[ "$(bash "$K/keel-lessons.sh" propose journal y constitution "Inject dispatchers" 2>/dev/null)" != "" ]'
WL="$(pool lease keel/journal)"
bash "$K/keel-pool.sh" clean >/dev/null 2>&1; rc=$?
check "pool clean refuses while a worktree is leased" '[ $rc != 0 ] && [ -d "$WL" ]'
pool release "$WL" >/dev/null
rm -f "$STORE/pool/wt-1.ready" "$STORE/pool/wt-2.ready"
WL="$(pool lease keel/journal)"
check "a worktree whose setup didn't finish is set up again before use" '[ -f "$STORE/pool/$(basename "$WL").ready" ]'
work "$WL" changed.kt x
check "changed lists what a commit would take" 'branch changed "$WL" | grep -q "changed.kt"'
rm -f "$WL/changed.kt"; pool release "$WL" >/dev/null
check "base-ref compares against origin's base branch" '[ "$(branch base-ref)" = origin/main ]'
bgr() { printf '{"tool_name":"Bash","cwd":"%s","agent_id":"r1","agent_type":"%s","tool_input":{"command":"%s"}}' "$T/app" "$1" "$2" | bash "$K/keel-bash-guard.sh" >/dev/null 2>&1; echo $?; }
check "read-only roles can read code at a branch" '[ "$(bgr keel:reviewer "git show keel/journal:dao.kt | head -20")" = 0 ] && [ "$(bgr keel:planner "git grep Dao origin/main")" = 0 ]'
check "read-only roles can't do anything else with Bash" '[ "$(bgr keel:researcher "rm -rf build")" = 2 ] && [ "$(bgr keel:reviewer "git diff > /tmp/x")" = 2 ] && [ "$(bgr keel:planner "git checkout main")" = 2 ]'
SP="$T/My R&D #2"; mkdir -p "$SP"; git clone -q -b main "$T/origin.git" "$SP/app" 2>/dev/null
printf 'plugins { id("com.diffplug.spotless") }\n' > "$SP/app/build.gradle.kts"
(cd "$SP/app" && bash "$K/keel-setup.sh" >/dev/null 2>&1); rc=$?
SPS="$(cd "$SP/app" && bash -c ". '$K/keel-lib.sh'; keel_store")"
check "setup works in a folder with spaces, & and #" '[ $rc = 0 ] && grep -qxF "main_root: $(cd "$SP/app" && pwd -P)" "$SPS/config.yaml" && grep -q "^format_cmd: ./gradlew spotlessApply$" "$SPS/config.yaml"'

echo "Round 3: Android projects"
check "local.properties is listed to copy into worktrees" 'grep -q "^copy_ignored: local.properties$" "$STORE/config.yaml"'
MR="$T/mono"; mkdir -p "$MR/android/app" "$MR/web"; git init -q -b main "$MR"
printf 'include(":app")\n' > "$MR/android/settings.gradle.kts"
printf 'android {\n  defaultConfig { applicationId = "com.example.mono" }\n  productFlavors { create("free") {} }\n}\n' > "$MR/android/app/build.gradle.kts"
printf '{}\n' > "$MR/android/app/google-services.json"
printf 'android/app/google-services.json\nandroid/local.properties\nwarm.txt\n' > "$MR/.gitignore"
printf 'sdk.dir=/x\n' > "$MR/android/local.properties"
git -C "$MR" add -A && git -C "$MR" commit -qm init
(cd "$MR" && bash "$K/keel-setup.sh" >/dev/null)
MS="$(cd "$MR" && bash -c ". '$K/keel-lib.sh'; keel_store")"
check "a Gradle project in a subfolder is found" 'grep -q "^project_dir: android$" "$MS/config.yaml" && grep -q "^stack: android$" "$MS/config.yaml" && grep -q "^app_id: com.example.mono$" "$MS/config.yaml"'
check "product flavours are flagged" 'grep -q "^product_flavors: yes$" "$MS/config.yaml"'
check "ignored files the build needs are found" 'grep -q "^copy_ignored: android/local.properties android/app/google-services.json$" "$MS/config.yaml"'
(cd "$MR" && bash "$K/keel-setup.sh" --variant freeDebug --force >/dev/null)
check "a chosen variant goes into every command" 'grep -q "^test_cmd: ./gradlew testFreeDebugUnitTest$" "$MS/config.yaml" && grep -q "^build_cmd: ./gradlew assembleFreeDebug$" "$MS/config.yaml" && grep -q "^install_cmd: ./gradlew installFreeDebug$" "$MS/config.yaml"'
sed -i.bak 's/^warmup_cmd:.*/warmup_cmd: pwd > warm.txt/; s/^baseline_cmd:.*/baseline_cmd:/' "$MS/config.yaml"
WM="$(cd "$MR" && bash "$K/keel-pool.sh" lease keel/mono)"
check "worktrees get the ignored files and stay clean" '[ -f "$WM/android/app/google-services.json" ] && [ -f "$WM/android/local.properties" ] && [ -z "$(git -C "$WM" status --porcelain)" ]'
check "warm-up runs in the Gradle project folder" '[ -f "$WM/android/warm.txt" ]'
printf '{"changed":true}\n' > "$MR/android/app/google-services.json"
(cd "$MR" && bash "$K/keel-pool.sh" release "$WM" --force >/dev/null 2>&1; bash "$K/keel-pool.sh" lease keel/mono >/dev/null)
check "a changed ignored file is copied again on the next lease" 'grep -q changed "$WM/android/app/google-services.json"'
EM="$T/empty"; git init -q -b main "$EM"; git -C "$EM" commit -q --allow-empty -m i; (cd "$EM" && bash "$K/keel-setup.sh" >/dev/null)
ES="$(cd "$EM" && bash -c ". '$K/keel-lib.sh'; keel_store")"
check "with no Gradle project, there are no commands (so checks fail, never pass)" 'grep -q "^stack: generic$" "$ES/config.yaml" && grep -q "^test_cmd: *$" "$ES/config.yaml"'

echo "Found in the sandbox run"
WI="$(pool lease keel/journal)"; work "$WI" id.kt x
check "commit refuses ids the stack can't place (T1)" '! branch commit "$WI" T1 "Upper case" >/dev/null 2>&1 && ! branch commit "$WI" task1 "Wrong" >/dev/null 2>&1'
check "commit accepts slice fix ids" 'branch commit "$WI" "s2 review" "Fix" >/dev/null'
pool release "$WI" >/dev/null

echo "Tokens and cost"
CD="$T/claude"; mkdir -p "$CD/projects/p/s1/subagents"
NOW="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
bash "$K/keel-log.sh" event journal research start
{
  printf '{"type":"assistant","timestamp":"2020-01-01T00:00:00.000Z","message":{"id":"old","model":"claude-opus-5-5","usage":{"input_tokens":999999,"output_tokens":999999}}}\n'
  printf '{"type":"user","timestamp":"%s","message":{"content":"keel-mark-abcdefgh"}}\n' "$NOW"
  printf '{"type":"assistant","timestamp":"%s","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":10,"cache_read_input_tokens":1000,"cache_creation_input_tokens":2000,"cache_creation":{"ephemeral_1h_input_tokens":2000,"ephemeral_5m_input_tokens":0}}}}\n' "$NOW"
  printf '{"type":"assistant","timestamp":"%s","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":100,"cache_read_input_tokens":1000,"cache_creation_input_tokens":2000,"cache_creation":{"ephemeral_1h_input_tokens":2000,"ephemeral_5m_input_tokens":0}}}}\n' "$NOW"
  printf '{"type":"assistant","timestamp":"%s","message":{"id":"m2","model":"claude-sonnet-5-5","usage":{"input_tokens":100,"output_tokens":200,"cache_creation_input_tokens":1000}}}\n' "$NOW"
  printf '{"type":"assistant","timestamp":"%s","message":{"id":"m3","model":"claude-haiku-5-5","usage":{"input_tokens":50000,"output_tokens":1000,"cache_read_input_tokens":60000}}}\n' "$NOW"
} > "$CD/projects/p/s1.jsonl"
printf '{"type":"assistant","timestamp":"%s","message":{"id":"m4","model":"claude-sonnet-5-5","usage":{"input_tokens":10,"output_tokens":10}}}\n' "$NOW" > "$CD/projects/p/s1/subagents/agent-x.jsonl"
check "finds this session's transcript from a marker" '[ "$(CLAUDE_CONFIG_DIR="$CD" bash "$K/keel-usage.sh" find-transcript keel-mark-abcdefgh)" = "$CD/projects/p/s1.jsonl" ]'
out="$(bash "$K/keel-usage.sh" record journal research "$CD/projects/p/s1.jsonl")"
L="$STORE/runs/journal.jsonl"
check "a reply split over several lines is counted once" 'grep "\"event\":\"usage\"" "$L" | grep "opus" | grep -q "\"output\":\"100\""'
check "opus is priced with the 1-hour cache write" 'grep "\"event\":\"usage\"" "$L" | grep "opus" | grep -q "\"cost_usd\":\"0.0182\""'
check "subagent transcripts are included" 'grep "\"event\":\"usage\"" "$L" | grep "sonnet" | grep -q "\"replies\":\"2\""'
check "long Haiku prompts use the long-context price" 'grep "\"event\":\"usage\"" "$L" | grep "haiku" | grep -q "\"cost_usd\":\"0.0305\""'
check "replies from before the stage are left out" 'echo "$out" | grep -q "115,430 tokens, \$0.05"'
sum="$(bash "$K/keel-log.sh" summary journal)"
check "the run summary shows tokens and cost by stage and model" 'echo "$sum" | grep -q "Tokens and API-equivalent cost" && echo "$sum" | grep -Eq "research +115430" && echo "$sum" | grep -q "claude-haiku-5-5"'

echo "Stable repo id, setup --force, restack decision, base sync, writers, cfg"
NR="$T/noremote"; git init -q -b main "$NR"
( cd "$NR" && echo x > a && git add -A && git commit -qm i && bash "$K/keel-setup.sh" >/dev/null )
id1="$(cd "$NR" && bash -c ". '$K/keel-lib.sh'; keel_repo_id")"
( cd "$NR" && git remote add origin "$T/origin.git" )
id2="$(cd "$NR" && bash -c ". '$K/keel-lib.sh'; keel_repo_id")"
check "adding a remote later doesn't change the repo id, so the store isn't orphaned" '[ "$id1" = "$id2" ] && case "$id1" in local-*) true ;; *) false ;; esac'

sed -i.bak 's/^pool_size:.*/pool_size: 5/; s/^allow_git_push:.*/allow_git_push: true/' "$STORE/config.yaml"
out="$(bash "$K/keel-setup.sh" --force)"
check "setup --force keeps the values you tuned" 'grep -q "^pool_size: 5$" "$STORE/config.yaml" && grep -q "^allow_git_push: true$" "$STORE/config.yaml" && echo "$out" | grep -q "kept your values for:"'
check "setup --force still regenerates detected values, and the baseline defaults to the build" 'grep -q "^build_cmd: ./gradlew assembleDebug$" "$STORE/config.yaml" && grep -q "^baseline_cmd: ./gradlew assembleDebug$" "$STORE/config.yaml"'
sed -i.bak 's/^baseline_cmd:.*/baseline_cmd:/' "$STORE/config.yaml"
check "keel-cfg reads a config value" '[ "$(bash "$K/keel-cfg.sh" get pool_size)" = 5 ] && [ "$(bash "$K/keel-cfg.sh" get no_such_key fallback)" = fallback ]'
check "the model routing keys exist" 'grep -q "^model_design: sonnet$" "$STORE/config.yaml" && grep -q "^model_fix: sonnet$" "$STORE/config.yaml"'

state new nr >/dev/null; WN="$(pool lease keel/nr)"
for t in t1 t2; do work "$WN" "nr-$t.kt" "$t"; branch commit "$WN" "$t" "NR $t" >/dev/null; done
bash "$K/keel-stack.sh" plan nr "s1:t1 s2:t2" >/dev/null; bash "$K/keel-stack.sh" cut nr >/dev/null; git -C "$WN" checkout -q --detach
git -C "$T/app" merge --no-ff -q -m "Merge s1" keel/nr--s1 && git -C "$T/app" push -q origin main 2>/dev/null
bash "$K/keel-stack.sh" mark-merged nr s1 >/dev/null
out="$(bash "$K/keel-stack.sh" needs-restack nr)"; rc=$?
check "a merge-commit merge needs no restack, only a retarget" '[ "$out" = no ] && [ $rc = 1 ]'
state new nq >/dev/null; WQ="$(pool lease keel/nq)"
for t in t1 t2; do work "$WQ" "nq-$t.kt" "$t"; branch commit "$WQ" "$t" "NQ $t" >/dev/null; done
bash "$K/keel-stack.sh" plan nq "s1:t1 s2:t2" >/dev/null; bash "$K/keel-stack.sh" cut nq >/dev/null; git -C "$WQ" checkout -q --detach
git -C "$T/app" merge --squash -q keel/nq--s1 && git -C "$T/app" commit -qm "Squash s1" && git -C "$T/app" push -q origin main 2>/dev/null
bash "$K/keel-stack.sh" mark-merged nq s1 >/dev/null
out="$(bash "$K/keel-stack.sh" needs-restack nq)"; rc=$?
check "a squash merge needs a restack" '[ "$out" = yes ] && [ $rc = 0 ]'

git -C "$T/reviewer" checkout -q main 2>/dev/null; git -C "$T/reviewer" pull -q --rebase origin main 2>/dev/null
echo more > "$T/reviewer/sync.txt"; git -C "$T/reviewer" add -A; git -C "$T/reviewer" commit -qm "remote work"; git -C "$T/reviewer" push -q origin main 2>/dev/null
out="$(branch sync-base)"
check "sync-base fast-forwards the local base after merges elsewhere" '[ "$(git -C "$T/app" rev-parse main)" = "$(git -C "$T/app" rev-parse origin/main)" ] && [ -f "$T/app/sync.txt" ] && echo "$out" | grep -q fast-forwarded'
check "sync-base is a no-op when already current" 'branch sync-base | grep -q "already up to date"'
echo local-only > "$T/app/local-only.txt"; git -C "$T/app" add -A; git -C "$T/app" commit -qm "local only"
branch sync-base >/dev/null 2>&1; rc=$?
echo more2 > "$T/reviewer/sync2.txt"; git -C "$T/reviewer" add -A; git -C "$T/reviewer" commit -qm "remote work 2"; git -C "$T/reviewer" push -q origin main 2>/dev/null
branch sync-base >/dev/null 2>&1; rc=$?
check "sync-base refuses a diverged base instead of merging" '[ $rc != 0 ] && [ -z "$(git -C "$T/app" log --merges -1 --format=%H origin/main..main)" ]'
git -C "$T/app" reset -q --hard origin/main

FDW="$STORE/features/journal"
check "the planner can write its plan into the Keel store" '[ "$(guard w1 keel:planner "$FDW/plan.md")" = 0 ]'
check "a reviewer can write a review file in the store" '[ "$(guard w2 keel:reviewer "$FDW/review/t1.md")" = 0 ]'
check "the archivist can write context files" '[ "$(guard w3 keel:archivist "$STORE/context/app.md")" = 0 ]'
check "the planner can't write into the repository" '[ "$(guard w1 keel:planner "$T/app/x.kt")" = 2 ]'
check "the planner can't touch a feature's state file" '[ "$(guard w1 keel:planner "$FDW/state")" = 2 ]'
check "a reviewer can't write into a pool worktree" '[ "$(guard w2 keel:reviewer "$WH/x.kt")" = 2 ]'
check "a reviewer can't write elsewhere on disk" '[ "$(guard w2 keel:reviewer "/tmp/elsewhere.txt")" = 2 ]'
check "keel-pr.sh refuses without arguments" '! bash "$K/keel-pr.sh" edit-body >/dev/null 2>&1 && ! bash "$K/keel-pr.sh" set-base 1 >/dev/null 2>&1'

echo "Readable artifact names"
state new names >/dev/null
p1="$(state path names evidence t3 "Nine library modules, settings includes, and one placeholder test")"
check "an evidence file is named after its task id and a short title" '[ "$p1" = "$STORE/features/names/implement/evidence/t3-nine-library-modules-settings-includes-and.md" ] && [ -d "$STORE/features/names/implement/evidence" ]'
p2="$(state path names evidence t3)"
check "later calls without a title print the same name" '[ "$p1" = "$p2" ]'
check "the name is remembered in the state, so another session gets it too" '[ "$(state get names slug.t3)" = nine-library-modules-settings-includes-and ]'
check "slice PR bodies and reviews get readable names too" '[ "$(state path names pr s1 "Catalog and build-logic foundation")" = "$STORE/features/names/implement/pr/s1-catalog-and-build-logic-foundation.md" ] && [ "$(state path names review t3)" = "$STORE/features/names/implement/review/t3-nine-library-modules-settings-includes-and.md" ]'
check "the UI evidence is a folder" '[ -d "$(state path names ui t7 "Roborazzi screens")" ]'
check "an id with no title is just the id" '[ "$(state path names evidence t9)" = "$STORE/features/names/implement/evidence/t9.md" ]'
state path names evidence "T 1" x >/dev/null 2>&1; rc=$?
check "bad ids and kinds are refused" '[ $rc != 0 ] && ! state path names nonsense t1 >/dev/null 2>&1'

echo "Feature layout: plan/ and implement/"
state new proj-412-login >/dev/null
FL="$(state dir proj-412-login)"
check "artifacts have fixed homes under plan/ and implement/" '[ "$(state file proj-412-login planner)" = "$FL/plan/planner.md" ] && [ "$(state file proj-412-login context-load)" = "$FL/plan/context-load.md" ] && [ "$(state file proj-412-login decisions)" = "$FL/plan/decisions.md" ] && [ "$(state file proj-412-login architect)" = "$FL/plan/architect.md" ] && [ "$(state file proj-412-login checker)" = "$FL/plan/checker.md" ] && [ "$(state file proj-412-login spec)" = "$FL/plan/spec.md" ] && [ "$(state file proj-412-login review)" = "$FL/implement/review.md" ] && [ -d "$FL/plan" ]'
check "spec sources go to plan/sources" '[ "$(bash "$K/keel-spec.sh" dir proj-412-login)" = "$FL/plan/sources" ]'
check "an unknown artifact name is refused" '! state file proj-412-login nonsense >/dev/null 2>&1'
printf '# Plan\n\n### t1: Login form\ntext\n### t2: Biometric prompt\ntext\n' > "$FL/plan/planner.md"
state approve-plan proj-412-login >/dev/null
check "plan approval hashes plan/planner.md" 'state plan-ok proj-412-login >/dev/null && printf -- "- t3\n" >> "$FL/plan/planner.md" && ! state plan-ok proj-412-login >/dev/null 2>&1'
printf '# Plan\n\n### t1: Login form\ntext\n### t2: Biometric prompt\ntext\n' > "$FL/plan/planner.md"
state approve-plan proj-412-login >/dev/null
state set proj-412-login task.t1 abcdef1234567 >/dev/null
IS="$FL/implement/implementation-state.md"
check "implementation-state.md is written after a state change, with task status" '[ -f "$IS" ] && grep -q "^# Implementation State: proj-412-login" "$IS" && grep -q "| t1 | Login form | COMMITTED | abcdef123 |" "$IS" && grep -q "| t2 | Biometric prompt | PENDING | - |" "$IS" && grep -q "^\*\*Status\*\*: BUILDING" "$IS"'
state set proj-412-login slices "s1:t1 s2:t2" >/dev/null; state set proj-412-login slice.s1.pr 7 >/dev/null; state set proj-412-login push approved >/dev/null; state set proj-412-login ci.s1 pass >/dev/null
check "slices, PR numbers, CI and the overall status are shown" 'grep -q "| s1 | t1 | keel/proj-412-login--s1 | #7 | - | pass |" "$IS" && grep -q "^\*\*Status\*\*: PR OPEN" "$IS"'
state new oldstyle >/dev/null; OL="$(state dir oldstyle)"
printf '# Old plan\n\n### t1: Legacy task\n' > "$OL/plan.md"; printf '# old research\n' > "$OL/research.md"; mkdir -p "$OL/evidence" "$OL/spec"
check "a feature from the older layout still resolves to its own files" '[ "$(state file oldstyle planner)" = "$OL/plan.md" ] && [ "$(state file oldstyle context-load)" = "$OL/research.md" ] && [ "$(bash "$K/keel-spec.sh" dir oldstyle)" = "$OL/spec" ] && [[ "$(state path oldstyle evidence t1 "Legacy task")" == "$OL/evidence/"* ]]'
state approve-plan oldstyle >/dev/null; check "an older-layout plan can still be approved" 'state plan-ok oldstyle >/dev/null'

echo "keel-verify.sh: checks without a model"
VC="$STORE/config.yaml"
setcfg() { sed -i.bak "s|^$1:.*|$1: $2|" "$VC"; }
setcfg format_cmd ""; setcfg lint_cmd ""; setcfg build_cmd "echo built"; setcfg test_cmd "echo tested"
cd "$T/app"
out="$(bash "$K/keel-verify.sh" "$T/app")"; rc=$?
check "a passing set of checks prints PASS and exits 0" '[ $rc = 0 ] && echo "$out" | head -1 | grep -q "^PASS (incremental" && echo "$out" | grep -q "| build |.*echo built.*| 0 |" && echo "$out" | grep -q "| test |.*echo tested.*| 0 |"'
setcfg test_cmd "echo broken >&2; false"
out="$(bash "$K/keel-verify.sh" "$T/app" --extra "echo never")"; rc=$?
check "a failing command is FAIL, with the failing output, and later steps are skipped" '[ $rc = 1 ] && echo "$out" | head -1 | grep -q "^FAIL" && echo "$out" | grep -q "Failed at test" && echo "$out" | grep -q "broken" && echo "$out" | grep -q "extra 1.*skipped"'
setcfg test_cmd ""
out="$(bash "$K/keel-verify.sh" "$T/app")"; rc=$?
check "no test command is a FAIL, never a pass" '[ $rc = 1 ] && echo "$out" | grep -q "no build/test command configured"'
setcfg test_cmd "echo tested"
printf '#!/bin/sh\necho "$@" >> "%s/gradle-args.txt"\n' "$T" > "$T/app/gradlew"; chmod +x "$T/app/gradlew"
setcfg build_cmd "./gradlew assembleDebug"; setcfg lint_cmd "./gradlew lintDebug"
bash "$K/keel-verify.sh" "$T/app" >/dev/null
check "Gradle commands always get --no-watch-fs, and no clean or --rerun-tasks in the default mode" 'grep -q "^--no-watch-fs assembleDebug$" "$T/gradle-args.txt" && ! grep -q "rerun-tasks\|clean" "$T/gradle-args.txt"'
: > "$T/gradle-args.txt"; bash "$K/keel-verify.sh" "$T/app" --full >/dev/null
check "--full cleans first and reruns every Gradle task" 'head -1 "$T/gradle-args.txt" | grep -q "clean" && grep -q "^--no-watch-fs assembleDebug --rerun-tasks$" "$T/gradle-args.txt" && grep -q "^--no-watch-fs lintDebug --rerun-tasks$" "$T/gradle-args.txt"'
rm -f "$T/app/gradlew"; setcfg build_cmd "echo built"; setcfg lint_cmd ""
setcfg format_cmd "echo x > fmt-changed.txt"
out="$(bash "$K/keel-verify.sh" "$T/app" --out "$T/evidence-out.md")"; rc=$?
check "files the format step changed are listed, and the report is written to --out" '[ $rc = 0 ] && echo "$out" | grep -q -- "- fmt-changed.txt" && grep -q "^# Verification" "$T/evidence-out.md" && grep -q "fmt-changed.txt" "$T/evidence-out.md"'
rm -f "$T/app/fmt-changed.txt"; setcfg format_cmd ""

echo "keel-ci-wait.sh: one verdict, no model"
mkdir -p "$T/ghstub"
cat > "$T/ghstub/gh" <<'GHEOF'
#!/bin/sh
case "$*" in
  *"/jobs"*) echo "build: Static checks and unit tests" ;;
  "api repos/"*"/pulls/"*) echo "abc1234567890" ;;
  "api repos/"*"/actions/runs?"*) printf '%s' "$STUB_RUNS" ;;
  "run view"*) echo "log line 1"; echo "FAILED: something broke" ;;
  *) exit 1 ;;
esac
GHEOF
chmod +x "$T/ghstub/gh"
export KEEL_CI_POLL=0 KEEL_CI_GRACE=0
ciw() { PATH="$T/ghstub:$PATH" STUB_RUNS="$1" bash "$K/keel-ci-wait.sh" 7 "${@:2}"; }
out="$(ciw "11 completed success
")"; rc=$?
check "green runs print PASS and exit 0" '[ $rc = 0 ] && echo "$out" | head -1 | grep -qx PASS'
out="$(ciw "11 completed failure
")"; rc=$?
check "a failed run prints FAIL with the job, step and log excerpt" '[ $rc = 1 ] && echo "$out" | head -1 | grep -qx FAIL && echo "$out" | grep -q "build: Static checks" && echo "$out" | grep -q "something broke"'
out="$(ciw "")"; rc=$?
check "no run for the commit is NO CI" '[ $rc = 2 ] && echo "$out" | head -1 | grep -qx "NO CI"'
out="$(ciw "11 in_progress 
" --timeout-min 0)"; rc=$?
check "a run still going when the budget ends is STILL RUNNING" '[ $rc = 3 ] && echo "$out" | head -1 | grep -qx "STILL RUNNING"'
out="$(ciw "10 completed cancelled
11 completed success
")"; rc=$?
check "a cancelled (superseded) run alongside a green one is a PASS" '[ $rc = 0 ] && echo "$out" | head -1 | grep -qx PASS'
ciw "11 completed success
" --record journal pr >/dev/null
check "--record stores the result for implementation-state" '[ "$(state get journal ci.pr)" = pass ]'
unset KEEL_CI_POLL KEEL_CI_GRACE

echo "keel-accept.sh: the acceptance ledger"
state new acc >/dev/null; AD="$(state dir acc)"; mkdir -p "$AD/plan"
cat > "$AD/plan/spec.md" <<'SPECEOF'
# Spec
## Requirements
- R1: Create the modules.
- R2 MUST: Hilt is set up.
## Acceptance criteria
- AC1 (R1): The build passes.
- AC2 (R2): The app launches on a device without crashing.
SPECEOF
cat > "$AD/plan/planner.md" <<'PLANEOF'
# Plan
### t1: Modules
### t2: Hilt
## Coverage
| Requirement | Tasks |
| --- | --- |
| R1 (the modules) | t1 |
| R2 MUST | t2, t2 (again) |
| AC1 | t1, t2 |
| AC2 | t2 |
PLANEOF
bash "$K/keel-accept.sh" init acc >/dev/null
AL="$AD/implement/acceptance.tsv"
lrow() { awk -F"$(printf '\037')" -v i="$1" -v n="$2" '$1==i {print $n}' "$AL"; }   # field n of row i
check "the ledger has a row per requirement and criterion, all unchecked at first" '[ "$(wc -l < "$AL" | tr -d " ")" = 4 ] && grep -q "^R1.*unchecked.*t1" "$AL" && grep -q "^AC1.*unchecked.*t1 t2" "$AL"'
check "a criterion that needs a human is marked manual from its text" '[ "$(lrow AC2 3)" = manual ]'
check "empty fields don't shift the columns: the text stays in its own column" '[ "$(lrow R1 6)" = "Create the modules." ] && [ "$(lrow R1 5)" = "" ] && [ "$(lrow R2 6)" = "Hilt is set up." ]'
state set acc task.t1 abc123 >/dev/null
check "rows become built once every task covering them is committed" '[ "$(lrow R1 3)" = built ] && [ "$(lrow AC1 3)" = unchecked ]'
state set acc task.t2 def456 >/dev/null
bash "$K/keel-accept.sh" gate acc >/dev/null 2>&1; rc=$?
check "the gate refuses while rows are built but not verified" '[ $rc = 1 ]'
out="$(bash "$K/keel-accept.sh" verified acc --evidence implement/evidence/feature.md)"
check "a passing whole-feature check turns built rows into pass, with evidence; manual rows stay" 'echo "$out" | grep -q "3 pass, 1 manual (4)" && [ "$(lrow R1 5)" = implement/evidence/feature.md ] && [ "$(lrow AC2 3)" = manual ]'
bash "$K/keel-accept.sh" set acc R2 fail implement/review/t2.md >/dev/null
bash "$K/keel-accept.sh" gate acc >"$T/gate.out" 2>&1; rc=$?
check "a failed row is shown by the gate" '[ $rc = 1 ] && grep -q "R2 \[fail\]" "$T/gate.out"'
bash "$K/keel-accept.sh" set acc R2 pass >/dev/null
bash "$K/keel-accept.sh" gate acc >/dev/null 2>&1; rc=$?
check "the gate passes when every row is pass or manual" '[ $rc = 0 ]'
bash "$K/keel-accept.sh" set acc R1 sideways >/dev/null 2>&1; rc=$?
check "a bad status is refused" '[ $rc != 0 ]'
bash "$K/keel-accept.sh" init acc >/dev/null
check "re-running init keeps statuses and evidence" '[ "$(lrow R1 3)" = pass ] && [ "$(lrow R1 5)" = implement/evidence/feature.md ]'
check "acceptance.md is a readable table and implementation-state shows the summary" 'grep -q "^| AC1 |" "$AD/implement/acceptance.md" && grep -q "^\*\*Summary\*\*: 4 pass\|^\*\*Summary\*\*: 3 pass" "$AD/implement/acceptance.md" && grep -q "^\*\*Acceptance\*\*:" "$AD/implement/implementation-state.md"'

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
