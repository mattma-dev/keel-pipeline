# Push approval, draft PR and CI `[PUSH]`, ending at Gate 2

Runs at the end of Review, and on its own for `/k pr <feature>`.

Let `S=${CLAUDE_PLUGIN_ROOT}/scripts`, `FB=$(bash $S/keel-branch.sh name <feature>)` and `BASE=$(bash $S/keel-branch.sh base-ref)` (`origin/<base>` when it exists: compare against this, never a possibly stale local base branch; for `gh` commands use the plain base branch name from config).

Start with `keel-log.sh event <feature> push start`; when this file ends (or stops), `keel-log.sh event <feature> push end` and `keel-usage.sh record <feature> push "$TRANSCRIPT"`.

## 1. Can Keel push at all?
If `open_prs` is `false` in config, there's no `origin` remote, or `gh auth status` fails: don't offer to push. Tell the user the branch `FB` is ready locally and that they can push it themselves. Set `keel-state.sh set <feature> push deferred` and stop.

## 2. Ask (end of Review only)
Show the user:
- the commits: `bash $S/keel-branch.sh commits <feature>`
- the size: `git diff --stat $BASE...$FB` (last line); for a sliced feature, the stack (`keel-stack.sh list <feature>`) with each slice's size
- the whole-feature check result from `FDIR/implement/evidence/feature.md`, and the acceptance ledger: `bash $S/keel-accept.sh summary <feature>`, with the rows that are not `pass` listed first (`keel-accept.sh gate <feature>` prints them). Anything not accepted is shown to the user; it isn't hidden by a green check
- the review table from `FDIR/implement/review.md`, unresolved items first
- for UI tasks, the UI check verdicts and the screenshots in `FDIR/implement/evidence/ui/` (open the key ones so the user sees them), plus anything it couldn't check
- the tokens and API-equivalent cost so far (`keel-log.sh summary <feature>`)
- how to look at it locally before deciding: `git log -p $BASE..$FB`, or in Android Studio check out the commit **detached** (`git checkout --detach $FB`). Don't check out the branch itself: Keel needs it free to lease, fix and restack; switch back before answering

Then ask with AskUserQuestion: **Push and open a draft PR** (for a sliced feature: **Push and open N stacked draft PRs**), or **Not yet**.
- Not yet: `keel-state.sh set <feature> push deferred`, log `keel-log.sh event <feature> push gate decision=deferred`, and tell the user to run `/k pr <feature>` when ready. Stop.
- Push: continue.

For `/k pr <feature>`, the command is the approval; don't ask again. First check the base hasn't moved since Review (`git merge-base --is-ancestor $BASE $FB`). If it has, lease, bring it up to date (`keel-branch.sh refresh WT`, or for a sliced feature `keel-stack.sh restack <feature> WT`, never `refresh`), check the whole feature (and each changed slice) with `keel-verify.sh --full`, and release, as in Review step 4.

## 3. Push and open the draft PR
1. `keel-state.sh set <feature> push approved` (the push scripts refuse to run without it).
2. **One PR:** `bash $S/keel-branch.sh push <feature>` (never forced), then `gh pr create --draft --base <base branch> --head $FB --title "<feature title>" --body-file <file>`, with the body written to the path `bash $S/keel-state.sh path <feature> pr feature "<feature title>"` prints.
3. **Sliced feature:** `bash $S/keel-stack.sh push <feature>`, then one draft PR per slice, bottom first: slice 1 with `--base <base branch>`, slice k with `--base <slice k-1 branch>`, `--head <slice k branch>`, titled `[k/N] <feature title>: <slice title>`. Each body is a file from `keel-state.sh path <feature> pr <sK> "<slice title>"`. Once all are open, put the stack list into each body with `bash $S/keel-pr.sh edit-body <pr> <file>` (`gh pr edit` fails on repos with classic Projects). Record each with `keel-stack.sh set-pr <feature> <sK> <number>`.

**Writing the description: from the net diff, short.** Base it on what the PR actually changes against its base, not on how the work was done: read `git diff --stat <base>...<head>` and skim the diff (for a slice, against the slice below it, or the base branch for slice 1). Follow `${CLAUDE_PLUGIN_ROOT}/templates/pr.md`:
- **Summary:** two or three lines: what this PR does and why, with the spec or ticket reference.
- **Changes:** at most about 8 bullets, grouped by area of the net result (modules, behaviour, config), each one line. Name files only when they matter. No per-task sections, no commit-by-commit narrative; intermediate steps that cancelled out aren't mentioned.
- **Testing:** one or two lines: what ran and passed (the checks, in one phrase), what was added, and the acceptance summary (`keel-accept.sh summary`, e.g. "11 pass, 1 manual").
- **Notes for reviewers:** only what a reviewer must know or do: a decision you made on the user's behalf, a risk, a reformat-only file list, a manual step (such as launching the app), anything not verified (for example CI hadn't run). Skip the section if there's nothing.
- Stack, for a sliced feature: one line per PR, and "Merge in order, starting with [1/N]".
Aim for about 25 lines, 40 at the very most. No coverage tables, review tables or acceptance-criteria lists: those stay in `FDIR` (`review.md`, `evidence/`).
4. Log `keel-log.sh event <feature> push pr_opened prs=<n>`.

## 4. Watch CI
Run `bash $S/keel-ci-wait.sh <pr> --record <feature> <key>` for the PR (for a stack, for every slice's PR; `<key>` is `pr` for a single PR, else the slice id), with the Bash tool's **background** option. It is a script, not an agent: it waits quietly, then prints one verdict (**PASS**, **FAIL** with the failing job, step and log excerpt, **NO CI**, or **STILL RUNNING**) and records `ci.<key>` for `implement/implementation-state.md`. **Wait quietly:** say nothing while it runs, and act once when it finishes.
- **NO CI:** the branch has no workflow that runs on this PR (a stacked PR whose branch predates the workflow, say). Say so, and rely on the local evidence for it.
- **STILL RUNNING:** the 25-minute budget ran out; run it again.
- **Green:** go to Gate 2.
- **Failure related to the change:** log `ci_fail`. `WT=$(bash $S/keel-pool.sh lease $FB)`, `keel-pool.sh touch WT $FB` (before every agent and check), `rebind`, send the failure to `keel:builder` with `model` set to `model_fix`, check with `keel-verify.sh --full`, commit after PASS with `keel-branch.sh commit WT ci "<what was fixed>"`, `keel-branch.sh push <feature>`, release, and watch again. At most `ci_fix_cycles` times, then escalate. If the cause would recur, propose a lesson (source `ci`).
  - **Sliced feature:** fix it on the failing slice (`git -C WT checkout --quiet <slice branch>`, fix, check, `keel-branch.sh commit WT "s<k> ci" "<what>"`, `git -C WT checkout --quiet --detach`), then `keel-stack.sh restack <feature> WT` and `keel-stack.sh push <feature>`: the slices above are rebased onto the fix and pushed with a lease.
- **Looks flaky or infrastructure:** say so with the log excerpt and ask whether to re-run (`gh run rerun <run-id> --failed`).

## 5. Gate 2
Mark the PR ready with `bash $S/keel-pr.sh ready <pr>` (for a stack, every slice's PR; tell the user to merge them in order, bottom first, running `/k merged <feature>` after each). Set `keel-state.sh set <feature> gate2 ready`; log `keel-log.sh event <feature> gate2 gate`. Show the PR link and its CI result, then tell the user: review and merge the PR yourself, then run `/k merged <feature>`.
