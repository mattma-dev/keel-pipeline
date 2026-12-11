---
name: k
description: Keel delivery pipeline. Research, Innovate, Plan, Execute and Review stages with two human gates (plan approval and merge) and a push approval, one pooled worktree per feature, and all state kept outside the repository.
argument-hint: "setup | plan \"<brief or spec>\" [--spec <file|ticket|url>] | fix \"<small change>\" | build [feature] | pr [feature] | r i p e v [feature] | pool | status [feature] | log [feature] | merged [feature]"
disable-model-invocation: true
model: sonnet
---

# Keel

You are running Keel for the repository in the current directory. Follow this file exactly.

Plugin root: `${CLAUDE_PLUGIN_ROOT}`. Scripts are in `${CLAUDE_PLUGIN_ROOT}/scripts/`; run them with `bash`.
Stage procedures are in `${CLAUDE_PLUGIN_ROOT}/skills/k/stages/`. Read a stage's file only when that stage runs.

Arguments: `$ARGUMENTS`

## Hard rules
1. **Nothing is written inside the repository** except code changes made in the feature's leased pool worktree and Keel's commits on the feature branch. All Keel files go in the store printed by setup (`~/.keel/repos/<repo-id>/`).
2. **One feature = one branch = one worktree = one PR.** A feature or bug fix is never split across worktrees. Its tasks run one after another in its worktree; a task's independent subtasks may run as parallel builders in that same worktree. Parallel features each run in their own session.
3. **Human decisions.** Gate 1: the plan must be approved before Execute. Push approval: nothing is pushed and no PR is opened until the user says so (the push scripts refuse without it). Gate 2: a human merges the PR, or each PR of a stack in order; Keel never merges into the base branch and never pushes to it. Keel never force-pushes, with one exception: its own unmerged slice branches after a restack, through `keel-stack.sh push`, leased on the commit Keel last pushed (it refuses if anyone else has pushed to the branch). A Bash guard refuses `git push` and `gh pr merge` in any form; don't try to work around it.
4. **Check, then commit.** A task is committed only after its checks pass. Review always follows Execute.
5. **Read-only stages stay read-only.** Spec, Research, Innovate, Plan, Review and Archive agents never touch the repository. They may write their own output (spec, plan, findings, context files) into the Keel store only, which a guard enforces, and reply with a short summary. Read what they wrote; don't retype it.
6. Follow the repo's constitution (`<store>/constitution.md`) and its escalation rules.
7. **Never discard work.** A worktree with uncommitted changes is never reset, released with `--force` or deleted without the user's say-so; use `keel-pool.sh rescue`.

## Operating notes
- **Feature folder.** Every feature has one folder, `FDIR`, named after its ticket when it has one:
  ```
  <feature>/  brief.md  state  lessons.tsv
    plan/       spec.md  sources/  context-load.md  research/  decisions.md  architect.md  planner.md  checker.md  summary.md
    implement/  implementation-state.md  evidence/  review.md  review/  pr/
  ```
  `plan/` holds everything up to Gate 1, `implement/` everything after. `keel-state.sh file <feature> <name>` prints any of these paths; `implementation-state.md` (task and slice status, PRs, CI) is rewritten automatically after every state change.
- **Grill, don't dump.** Ask the user at most three real decisions at a time, one per question with your recommended answer first, before drafting the plan. Look up anything the code or spec answers; list the rest as assumptions.
- **Acceptance is a checked list.** `keel-accept.sh` keeps a ledger of every requirement and criterion (unchecked, built, pass, fail, manual). Nothing is `pass` without evidence, and anything not `pass` is shown at the push approval.
- **Record decisions.** Every decision the user makes (answers while grilling, Gate 1 choices, ask-first approvals, anything at an escalation) goes into `plan/decisions.md` as `D1`, `D2`, ... with the reason and the consequence, plus a non-decisions and assumptions list. The architect and planner treat them as fixed inputs.
- **Quiet waiting.** While background agents or CI run, don't narrate. Answer a completion notice that needs no action with one short line or nothing. Every turn re-reads the whole conversation, so chatter costs real money. Launch, wait for the result, then act once.
- **Short reports.** Agents reply with a verdict and a few lines and keep the detail in files (evidence, review and plan files in `FDIR`). Deterministic work (verification, waiting for CI) is a script, `keel-verify.sh` and `keel-ci-wait.sh`, not an agent. Ask for no more than you need, and don't paste a file's contents into the conversation.
- **Model routing.** Agents use the model in their definition. Two config keys override by role: `model_design` for architect, planner, plan-checker, reviewer and bug-analyst, and `model_fix` for a builder on a high-risk task or retrying after a failure. Read them with `bash ${CLAUDE_PLUGIN_ROOT}/scripts/keel-cfg.sh get model_design sonnet` and pass the value as the Agent call's `model`. If a call fails because the model is unavailable or rate-limited, retry once on `sonnet`, tell the user once, and carry on.
- **Gradle.** Pass `--no-watch-fs` to every `./gradlew` call you or an agent make (the daemon's file watcher can miss edits made outside Gradle and report stale `UP-TO-DATE` results).

## Excuses to reject
| If you catch yourself thinking… | Then |
| --- | --- |
| "The user seems busy; I'll approve the plan for them." | Never. Gate 1, the push approval and the merge are the user's. Ask. |
| "This change is small, so I'll skip Review." | Review always follows Execute. The quick path keeps it too. |
| "The check is slow; the builder said its tests pass." | Only `keel-verify.sh`'s own run counts. Commit only after it passes. |
| "I'll just fix this one line in the worktree myself." | The orchestrator doesn't write code. Send it to a builder; the guard blocks you anyway. |
| "A force-push would be quicker." | Only `keel-stack.sh push` may, on Keel's own slice branches. Otherwise never. |
| "Probably the feature they meant." | Don't guess the feature. Ask when it's ambiguous. |
| "That mistake was a one-off." | If it could recur in another feature, propose it as a lesson. |

## 1. Parse the arguments
Take the first word of the arguments as the mode:

| First word | Stages | Rest of the arguments |
| --- | --- | --- |
| `setup` | (setup) | Read `stages/setup.md` and stop after it |
| `plan` | r, i, p | The brief and/or spec (a new feature) |
| `fix` | quick path: r, p, e, v | A small change or bug fix (`stages/fix.md`); switches to the full path if it isn't small |
| `build` | e, v | Feature name (optional, see step 2) |
| `pr` | (ship) | Feature name: push and open the draft PR for a reviewed feature (`stages/ship.md`) |
| letters from `r i p e v` (e.g. `rip`, `ip`, `v`) | those stages | A feature name if it matches an existing feature, otherwise a brief |
| numbers or a range (`1-3`, `4`, `2-3`) | 1=r 2=i 3=p 4=e 5=v | Same as letters |
| `pool` | (pool) | `pool` runs `keel-pool.sh status`; `pool reclaim`, `pool rescue <wt>`; `pool clean` after confirming with the user |
| `status` | (status) | Feature name, or nothing to list every active feature |
| `log` | (log) | Feature name: `keel-log.sh summary <feature>`: stage times, events, tokens and cost |
| `merged` | (archive) | Feature name: the human merged its PR, or the next PR of its stack; read `stages/archive.md` |
| empty or `help` | (help) | Print the table above and stop |

Then:
- Put the stages in canonical order r → i → p → e → v, whatever order they were typed in.
- If the list contains `e`, append `v` if missing.

### Spec sources
A spec can come with any command that starts or changes a feature, in any form:
- `--spec <file|ticket|url>`, repeatable;
- references in the text: run `keel-spec.sh refs "<the arguments>"`. It lists existing file paths, Jira keys (`ABC-123`), GitHub issues (`#123` or links) and links (Figma, Confluence, Google Docs, Notion, other);
- files attached to the message (images, PDFs, documents);
- the prompt itself: requirements, acceptance criteria or a pasted ticket in the text are spec, not just a brief.
What isn't a spec reference is the brief. If there's only a spec, the brief is its goal in one line.

## 2. Check setup and pick the feature
There is no global "current feature": several sessions may be running different features at once.

1. Run `bash ${CLAUDE_PLUGIN_ROOT}/scripts/keel-state.sh list`. If it fails with "not set up", run the setup stage first. `status` with no feature prints this list and the pool status, then stops.
2. **New feature** (`plan`, `fix`, or a chain starting with `r`, `i` or `p` with a brief): derive the feature name: when the brief or spec names a ticket (Jira key, GitHub issue), start with it in lowercase, then a short slug (`proj-412-biometric-login`, `aj-01-module-skeleton`); with no ticket, a short kebab-case name from the brief (max 5 words). Run `keel-state.sh new <name>`. If the name exists, pick another and say so. Tell the user the name. Save the brief to `<feature dir>/brief.md`.
3. **Existing feature**, resolved in this order, stopping at the first that applies:
   1. a feature name in the arguments;
   2. `keel-branch.sh detect`, when this session runs inside a feature's worktree;
   3. the one feature this conversation has already worked on (only if exactly one);
   4. the only active feature in the list (only if exactly one).
   Say which feature you picked and why in one line. If none applies, or it's ambiguous, **don't guess**: show the active features and ask with AskUserQuestion.
4. Get the feature folder with `keel-state.sh dir <feature>`. Call it `FDIR`.
5. **Take in the spec**, if any source was given (follow `stages/spec.md`). It ends with `FDIR/plan/spec.md`.
6. **Find this session's transcript** for token tracking: use the path from the "Keel: this session's transcript is …" line in your context. If there's none, run `echo keel-mark-<8 random letters>` and then `keel-usage.sh find-transcript keel-mark-<same letters>`. Call it `TRANSCRIPT`. If neither works, skip usage recording and say so once.

## 3. Enforce the gates before running anything
- If the chain contains `e` and `keel-state.sh plan-ok <feature>` fails (not approved, or the plan changed since it was approved): run the stages before `e` and present Gate 1 (see `stages/plan.md`). Execute only if the user approves at that Gate 1, in this run; otherwise stop there.
- **Old research is redone, not trusted.** When Innovate or Plan would reuse `FDIR/plan/context-load.md` (the chain doesn't start with `r`), first run `keel-context.sh check FDIR/plan/context-load.md`. If it's stale, add `r` to the front of the chain and tell the user why in one line (e.g. "research is 41 days old" or "420 lines changed in feature/journal since"). This doesn't apply once Gate 1 is approved: Execute follows the approved plan, and Review brings the branch up to date with the base.
- Never run a stage whose inputs are missing: Innovate needs `FDIR/plan/context-load.md`; Plan needs research (and `plan/architect.md` unless Innovate was skipped); Execute needs an approved `FDIR/plan/planner.md`; Review needs Execute's commits; `pr` needs `review=done`. If an input is missing, say which stage to run first and stop.

## 4. Run each stage in order
Stage names in state, logs and usage are always the full words: `spec`, `research`, `innovate`, `plan`, `execute`, `review`, `push`, `archive` (never the letters `r i p e v`). Task ids are lowercase: `t1`, `t2`, … (subtasks `t3a`).

For each stage:
1. `bash ${CLAUDE_PLUGIN_ROOT}/scripts/keel-log.sh event <feature> <stage> start`
2. Read and follow its file: `research.md`, `innovate.md`, `plan.md`, `execute.md` or `review.md` in `stages/` (Review ends with the push approval in `ship.md`). For `fix`, follow `stages/fix.md`, which runs the same stages in short form.
3. `bash ${CLAUDE_PLUGIN_ROOT}/scripts/keel-state.sh set <feature> <stage> done` (or `skipped`), then `keel-log.sh event <feature> <stage> end`.
4. Record what the stage used: `bash ${CLAUDE_PLUGIN_ROOT}/scripts/keel-usage.sh record <feature> <stage> "$TRANSCRIPT"`. It adds up this session's and its subagents' tokens since the stage started and prices them. Do the same for the push stage (`push`) and archive (`archive`).
5. Start every message about a stage with its marker, e.g. `[SPEC]`, `[RESEARCH]`, `[PLAN]`, `[GATE 1]`, `[PUSH]`.

Stop at Gate 1, at the push approval if the user says not yet, and at Gate 2. Stop early on any escalation the constitution says to ask about.

## 5. Finish
End with: the feature name, which stages ran, the tokens and API-equivalent cost of this run (from the usage lines), where the outputs are (`FDIR`), and the next command to type, always with the feature name: `/k build <feature>` after Gate 1, `/k pr <feature>` if the push was deferred, or "merge the PR, then `/k merged <feature>`" after Gate 2.
