# Stage: Plan `[PLAN]`, ending at Gate 1

Goal: an approved, checkable plan. Outputs: `FDIR/plan/planner.md`, `FDIR/plan/checker.md` (GO/NO-GO report), `FDIR/plan/summary.md`, and `FDIR/plan/decisions.md` (every decision the user made while planning).

Start: `keel-state.sh reset-plan <feature>` if a plan already exists, so a new or revised plan always needs approving again.

## 0. Grill before drafting
Decisions are cheapest to settle before the plan exists; settled after, they pile up as a long list at Gate 1.
1. Collect what the plan can't proceed without: the spec's open questions and conflicts (`FDIR/plan/spec.md`), the architect's choices when its options differ materially (`FDIR/plan/architect.md`), and context gaps that need a human (`FDIR/plan/context-load.md`).
2. **Look up facts, ask only decisions.** Whatever the code, spec, config or constitution answers is answered, not asked.
3. Of what's left, take at most **three** that would change the plan's shape (scope, approach, a risk the user must accept, a new dependency or exemption). Ask them with AskUserQuestion, one decision per question, your recommended answer first and marked "(Recommended)". Ask a second round only if an answer opens a new blocking decision.
4. Everything else gets your recommended default and is listed as an assumption.
5. Write the answers (with their reasons) and the assumptions to `FDIR/plan/decisions.md` before the planner runs; the architect and planner treat them as fixed. Nothing to ask? Skip this step and say so in one line.

## 1. Draft the plan
Use `keel:planner` (model: the config's `model_design`) with the output path `FDIR/plan/planner.md` (it writes the plan itself and replies with the task count, slices, ask-first items and open questions; a revision overwrites the file) and the brief, `FDIR/plan/spec.md` if present, `FDIR/plan/context-load.md`, `FDIR/plan/architect.md` (the recommended option, unless Innovate was skipped), the config's `screenshot_tool`, `pr_max_lines` and `pr_max_tasks`, the constitution and the stack profile (`${CLAUDE_PLUGIN_ROOT}/profiles/<stack>.md`). For bugs, first run `keel:bug-analyst` to confirm or refute the root cause against the code, and pass its verdict to the planner.

Keep the plan short: about 120 lines for a normal feature, the compact format in `${CLAUDE_PLUGIN_ROOT}/templates/plan/planner.md`, shared conventions once at the top, no restated research. A plan well over that is sent back for trimming at the check step.

The plan must contain, for every task:
- `id` (`t1`, `t2`, …), title, module, risk (low/medium/high) and why
- files to create and modify
- acceptance criteria, each one testable
- dependencies on other task ids
- the spec requirements it covers (`covers: R1, R3`), when there's a spec
- verification: the exact commands that prove it works. These are for the verification script (`keel-verify.sh --extra`); the builder only runs the narrowest build and tests for what it touched
- `ui: yes|no`; for UI tasks, the screens, states, design references and screenshot tests
- **a short numbered checklist** (at most 7 one-line steps); Execute may only do these steps
- optionally, **parallel subtasks** (`t3a`, `t3b`, … with disjoint files, after an optional `contract` step) when the task has independent parts worth separate agents

Prefer thin end-to-end slices (one working path through all layers) over layer-by-layer tasks.

**CI first.** If the feature adds the repository's CI workflow (or the repo has none), put a first task that creates it, running the checks that exist at that point (build, lint, unit tests), in the first slice, with a trigger that covers stacked PRs (`pull_request` with no branch filter). Later slices extend the workflow with the checks they add, so every slice is verified remotely instead of the last one only.

## 2. Order the tasks, and slice a large feature into stacked PRs
The whole feature is built in one worktree, one task at a time. List the tasks in the order they'll be built: every task comes after the tasks it depends on. Each task becomes one commit.

**Small enough for one PR** (estimated under `pr_max_lines` changed lines and at most `pr_max_tasks` tasks, from config): one PR, no slices.

**Bigger than that:** group consecutive tasks into **slices** (`s1`, `s2`, …), each its own small PR, stacked: slice 2's PR sits on slice 1's branch, and they're merged in order. Each slice:
- stays under the limits;
- **is safe to merge on its own:** it builds, its tests pass, and it exposes nothing half-finished. Put user-visible parts behind the repo's feature flag if it has one, or order the slices so invisible layers (data, domain) land first and the UI that uses them last;
- has a one-line title saying what it delivers.
Add a slices section to `FDIR/plan/planner.md`: slice, title, tasks, estimated lines, why it's safe to merge alone.

If parts of the work are independent deliverables (separate user-facing features), propose separate features (each its own `/k plan`) instead, in Open Questions.

## 3. Check the plan with fresh eyes
Use `keel:plan-checker` (model: `model_design`; it hasn't seen the drafting) with the output path `FDIR/plan/checker.md` (it follows `${CLAUDE_PLUGIN_ROOT}/templates/plan/checker.md`, writes the full check and replies GO or NO-GO with the reasons) and the plan, brief, spec, constitution, `BASE` and the config's `pr_max_lines` and `pr_max_tasks`. It checks constraints (constitution), feasibility against the code, scope against the brief, task order, risk mitigations and the testability of every acceptance criterion, and returns GO or NO-GO with reasons.
- On NO-GO, send the findings back to the planner and re-check. At most 2 revision cycles; log each with `keel-log.sh event <feature> plan revision`.
- Still NO-GO after 2: present Gate 1 anyway, with the unresolved issues at the top.


## 4. Gate 1
Write `FDIR/plan/summary.md`, one page (this one is yours; keep it short):
- the goal in one sentence
- the chosen approach and the alternatives considered (from `plan/architect.md`), in two or three lines
- a table: order, task, slice (if sliced), risk, UI (yes/no), parallel subtasks (how many), files touched
- for a sliced feature, the stack: slice, title, tasks, estimated lines, why it's safe to merge alone
- with a spec: the coverage table (requirement → tasks, or out of scope and why)
- plan-checker verdict and any unresolved issues
- the baseline result from Research (the base builds, or what failed)
- the assumptions made (from `plan/decisions.md`), shown, not asked, and at most three questions that are still genuinely open

When the user answers (or approves with defaults), write `FDIR/plan/decisions.md` (`${CLAUDE_PLUGIN_ROOT}/templates/plan/decisions.md`): each decision they made as D1, D2, ... with their reason and the consequence, and what was assumed instead of confirmed. A revision starts from it. Show the summary, then ask with the AskUserQuestion tool: **Approve**, **Approve with a different option** (name it), **Revise** (with notes), or **Stop**.
- Approve: `keel-state.sh approve-plan <feature>`, then `bash $S/keel-accept.sh init <feature>` to build the acceptance ledger (one row per requirement and criterion, or per task when there's no spec; `implement/acceptance.md`) (it records the plan exactly as approved; Execute refuses a plan changed since); for a sliced feature, record the slices with `keel-stack.sh plan <feature> "s1:t1,t2 s2:t3 …"`; log `keel-log.sh event <feature> gate1 gate decision=approved`. If the chain continues to `e`, go on to Execute.
- Different option or Revise: update the plan from the notes, re-run step 3, and ask again (the plan stays unapproved until the user approves this version). If the user's notes correct something Keel will get wrong again (a convention, a module boundary, a pattern to avoid), propose it as a lesson (`keel-lessons.sh propose <feature> gate1 <target> "<rule>"`): the user's corrections are the most valuable lessons.
- Stop: `keel-state.sh set <feature> gate1 rejected` and end.
