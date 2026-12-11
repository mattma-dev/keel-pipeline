# Stage: Review `[REVIEW]`, ending at the push approval

Goal: catch what the builders couldn't see in their own work, fix blockers, bring the branch up to date with the base, then ask the user whether to push. Output: `FDIR/implement/review.md`.

Let `S=${CLAUDE_PLUGIN_ROOT}/scripts`, `FB=$(bash $S/keel-branch.sh name <feature>)` and `BASE=$(bash $S/keel-branch.sh base-ref)` (`origin/<base>` when it exists: compare against this, never a possibly stale local base branch; for `gh` commands use the plain base branch name from config).

**Quick path:** if `keel-state.sh get <feature> lane` is `quick`, run only step 1 (one reviewer on the task's commit) and steps 3–7; skip the holistic pass.

Reviews read the branch straight from the repository's shared `.git`, read-only. No worktree is needed until there's something to fix. **The main checkout's files may be on another branch or have local edits**, so reviewers read code at the branch, not from disk: `git show $FB:<path>`, `git grep <pattern> $FB`, `git diff $BASE...$FB`. Tell every reviewer this.

1. **Per-task review, fresh context, where it earns its cost.** A per-task reviewer is worth it for tasks the plan marks **high risk**, tasks with `ui: yes`, and tasks whose evidence shows a deviation or a fix cycle. For the other tasks the verification evidence and the slice or holistic reviewer below are enough (10 reviewers on a clean 8-task feature found nothing the verification run hadn't). Launch `keel:reviewer` (model: `model_design`; it has not seen the building) for each such task. Give it: the task block from `FDIR/plan/planner.md`, the task's commit (`git show <commit>`, from `keel-state.sh get <feature> task.<id>`), and the evidence file. Give each reviewer an output path from `bash $S/keel-state.sh path <feature> review <task-id> "<task title>"` (`FDIR/implement/review/<task-id>-<short-title>.md`) (it writes every finding there and replies `blockers: N, notes: M` plus the blocker lines). It checks:
   - **Plan fidelity:** every checklist step done; any change outside the task's files or checklist is a deviation.
   - **Correctness:** bugs, edge cases, error handling, concurrency, lifecycle.
   - **Tests:** every acceptance criterion covered by a test that would fail without the change.
   It reports **only material findings** (correctness, requirements or scope) with file and line, and labels each `blocker` or `note`. Style preferences are not findings.
   Launch all task reviewers in one message so they run in parallel; they only read.
2. **Holistic pass.** One more `keel:reviewer` reads the whole feature diff (`git diff $BASE...$FB`) and looks for problems no single task shows: duplicated abstractions, inconsistent naming, conflicting changes, an API used differently in two places. **Sliced feature:** also one `keel:reviewer` per slice on its own diff, which also covers plan fidelity for that slice's tasks that got no per-task reviewer (`git diff <slice below, or base>...<slice branch>`), checking the slice makes sense as a PR on its own and doesn't expose unfinished work.
3. **Is the base branch ahead?** `git merge-base --is-ancestor $BASE $FB` (`base-ref` already fetched). If that fails, other work has landed on the base since this feature started.
4. **Fix and refresh, once.** Only if there are blockers or the base is ahead:
   1. `WT=$(bash $S/keel-pool.sh lease $FB)` (exit 75: every worktree is busy; tell the user and stop, `/k v <feature>` resumes). Run `keel-pool.sh touch WT $FB` before every agent and check below; stop if it fails.
   2. For each `blocker`: `keel-pool.sh rebind WT` (before every builder, so the guard lets it edit), send the finding to `keel:builder` with `model` set to `model_fix`, check with `keel-verify.sh`, and only after PASS commit it with `keel-branch.sh commit WT review "<short description>"`. **Sliced feature:** fix it on the slice it belongs to: `git -C WT checkout --quiet <slice branch>`, fix, check, commit with `keel-branch.sh commit WT "s<k> review" "<short description>"`, then `git -C WT checkout --quiet --detach`; after all fixes, step 3 restacks. One cycle per blocker; anything still failing stays uncommitted, so rescue it (`keel-pool.sh rescue WT`) and list it as unresolved. Log each finding with `keel-log.sh event <feature> review finding severity=<blocker|note>`.
   3. `bash $S/keel-branch.sh refresh WT` brings in the latest base: a rebase while the branch has never been pushed, a merge once it has. **Sliced feature:** use `bash $S/keel-stack.sh restack <feature> WT` instead; it rebases each slice onto the one below and the lowest onto the latest base, carrying review fixes up the stack. **Exit 2 means a conflict:** it was aborted; list the files as unresolved and don't resolve them yourself.
   4. If anything changed, run `bash $S/keel-verify.sh WT --full --out FDIR/implement/evidence/feature.md` on the whole feature again, then `keel-accept.sh verified <feature> --evidence implement/evidence/feature.md` (for a sliced feature, `--full` on each slice that changed, as in Execute).
   5. `bash $S/keel-pool.sh release WT`.
4b. **Acceptance ledger.** Show reviewers `FDIR/implement/acceptance.md`: a reviewer who finds a requirement or criterion not met says which row. Record each such finding with `bash $S/keel-accept.sh set <feature> <id> fail <review file>`, and fix it as a blocker. Rows the reviewers confirm stay as they are; never mark a row `pass` by hand without evidence.
5. **Write `FDIR/implement/review.md`** (short; link the files in `FDIR/implement/review/` instead of copying them): a table of task, check result, UI check result (for UI tasks) and findings (blockers fixed or open, notes); spec coverage, if there's a spec; every deviation from the plan with the reviewer's reasoning; whether the branch was refreshed and how; anything unresolved.

6. **Lessons.** For each blocker that was a mistake likely to recur, propose a lesson (`keel-lessons.sh propose <feature> review:<task> <target> "<rule>"`), as described in `execute.md`.

7. **Close the stage before the push question:** `keel-state.sh set <feature> review done`, `keel-log.sh event <feature> review end`, and record usage (`keel-usage.sh record <feature> review "$TRANSCRIPT"`). The push approval in `ship.md` is its own stage (`push`), so `/k pr <feature>` works later even if the user says "not yet".

Then go to `ship.md` for the push approval.

Keel never merges into the base branch.
