# Keel

A gated delivery pipeline for Claude Code: **Research → Innovate → Plan → Execute → Review**, with two human gates (plan approval and merge) plus a push approval, one pooled worktree per feature, check-then-commit for every task, fresh-context review, and a run log that measures every feature. All state lives outside your repository.

Android is the first supported stack. Other stacks plug in through a stack profile.

## Install

Keel is distributed as a Claude Code plugin from this repository.

```
/plugin marketplace add mattma-dev/keel-pipeline
/plugin install keel@keel-marketplace
```

Then let Claude Code write to Keel's store and worktree pool. In `~/.claude/settings.json`:

```json
{ "permissions": { "additionalDirectories": ["~/.keel"] } }
```

`/k setup` also writes a recommended permission set to `~/.keel/repos/<repo-id>/permissions.json` and offers to merge it into your settings (only with your OK):
- **allow** Keel's scripts, Gradle, `git fetch`, read-only `gh` and `adb` commands, and edits under `~/.keel`, so long runs don't stop for routine prompts;
- **ask** before recording a plan or push approval, `release --force` and `pool clean`, so an agent can't approve its own plan or push, or discard work, without you seeing a prompt;
- **deny** editing Keel's state files, and `git push`, `git reset --hard`, `git clean`, `git rebase`, `git merge`, `git branch -D` and `gh pr merge` typed directly.

Hooks back this up in every permission mode:
- **A Bash guard** refuses `git push` in any form (`git -C <dir> push`, after `&&` or a newline) and `gh pr merge` in a Keel repository, from any session or agent; Keel pushes only through its scripts, which refuse until you've approved. It also stops builders and test writers from committing, switching branches or rewriting history, and stops parallel builders from writing files from the shell.
- **An edit guard** makes paths canonical first (no `..`, no `//`, symlinks resolved), so agents can't edit outside their worktree.
- **New feature branches track nothing**, so a bare `git push` (yours, or Android Studio's) can't land on the base branch.

Optional, recommended for Android: Google's official Android skills.

```
/plugin marketplace add android/skills
/plugin install android-skills@android-skills
```

## Use

From the root of the repository you want to work on:

| Command | What runs | Stops at |
| --- | --- | --- |
| `/k setup` | Detects stack, modules and commands; writes config and constitution to the store | Done |
| `/k plan "add biometric login"` | Spec intake (if any) → Research → Innovate → Plan | **Gate 1**: approve options and plan |
| `/k plan PROJ-412`, `/k plan --spec docs/login.md`, `/k plan` + attached mockups | Same, from a ticket, file, link or attachment | Gate 1 |
| `/k fix "crash when rotating the journal screen"` | Quick path for a small change: short research, a one-task plan, the same checks, review and push approval. Switches to the full path if the change isn't small | Gate 1 (short) |
| `/k build <feature>` | Execute → Review on the approved plan | **Push approval**: push and open a draft PR, or not yet |
| `/k pr <feature>` | Push, draft PR, CI watch and fixes (if you said "not yet") | **Gate 2**: you merge the PR |
| `/k merged <feature>` | After the PR is merged: approves lessons, updates the knowledge base, prints the run summary. For a stack, run it after each PR: the rest are rebased onto the base and the next one is retargeted | Done, or the next PR |
| `/k rip`, `/k 1-3` | Same as `plan` | Gate 1 |
| `/k ip <feature>` | Innovate → Plan, reusing research | Gate 1 |
| `/k v <feature>` | Review only | Push approval |
| `/k status` | Every active feature and the pool; `/k status <feature>` for one | |
| `/k pool`, `/k log <feature>` | Pool status, run summary | |

Stage letters: `r` Research, `i` Innovate, `p` Plan, `e` Execute, `v` Review (or 1–5). Stages always run in that order; no chain can pass a gate; Review always follows Execute; Innovate is skipped automatically on small, obvious changes.

**Several features at once:** run `/k` in a separate Claude Code session for each feature. There's no shared "current feature": commands take the feature name. Without one, Keel uses the feature this session is already working on, or the only active one, and asks if that's ambiguous. See [Running several features](#running-several-features).

## How it works

- **Spec, in any form:** a file, a Jira key, a GitHub issue, a Figma, Confluence, Google Docs or Notion link, attached files, or requirements pasted into the prompt, given with any command (`--spec` or just in the text). Keel copies or fetches each source into the feature's folder (never touching the original), and a spec reader turns them into one spec with numbered requirements, acceptance criteria, UI states with design references, conflicts and open questions. Sources it can't read are named, not guessed. Adding a spec to an approved feature shows what changed and asks whether to re-plan.
- **Research** runs parallel read-only researchers, one per relevant module, and compacts their findings into one short file. Durable facts go to a per-repo knowledge base that grows with each feature. Every saved file is stamped with when it was written and the base-branch commit it describes. If it's older than `context_max_age_days` (90) or more than `context_max_changed_lines` (300) have changed in its code since, it's treated as stale and the module is researched again instead of trusted. The same check runs before Innovate or Plan reuses a feature's earlier research.
- **Innovate** has an architect propose 2–3 approaches with trade-offs and a recommendation.
- **Plan approval is tied to the exact plan:** Gate 1 records a hash of `plan/planner.md`, and Execute refuses a plan that changed after approval; re-planning always needs approving again.
- **Plan** turns the chosen approach into small tasks in build order, each with acceptance criteria, verification commands, the spec requirements it covers, a UI flag, and a numbered checklist. A task with independent parts (say, data layer and UI) can be split into parallel subtasks with separate files, after a short shared-contract step. Every spec requirement must map to a task or be marked out of scope. A feature too big for one PR is proposed as several features. An independent plan checker returns GO/NO-GO (up to two revision cycles) before Gate 1.
- **Grill, then plan.** Before drafting, Keel asks you at most three real decisions (one per question, with its recommended answer first), looks up everything else, and lists the rest as assumptions in `plan/decisions.md`, so Gate 1 isn't a long list of questions.
- **Acceptance is a checked list.** `keel-accept.sh` keeps a ledger of every requirement and acceptance criterion (`implement/acceptance.md`): unchecked, built, pass, fail or manual, each with evidence. Rows become `pass` only after the whole-feature check, reviewers can mark one `fail`, and whatever isn't `pass` is shown at the push approval and in the PR's Testing line (after Anthropic's feature list for long-running agents).
- **Execute** leases one pool worktree for the feature and builds the tasks one after another. Parallel subtasks get one builder each, at the same time, in the same worktree; the path guard gives each file to the first builder that edits it, so they can't overwrite each other. Each task gets tests for its acceptance criteria and a verification script (`keel-verify.sh`, no model involved) that runs format, lint, build and tests. **Tasks that change the UI also get a UI check:** screenshot tests for the task's screens and states, a check that no other screen changed, a visual comparison of each screen against the spec's designs (Figma exports or attached mockups), and, with a device or emulator connected, a launch with a screenshot and a crash check. **Only a passing task is committed**, one commit per task. Failures get a bounded number of fix cycles, then escalate. After the last task the whole feature is checked again and the worktree is released. Builders may only follow their checklist; anything else is a reported deviation.
- **Review** runs fresh-context reviewers per task commit plus one holistic pass, reading the branch without a worktree and reporting only material findings. Blockers get one fix cycle, and the branch is brought up to date with the base (rebase while unpushed, merge after). Then Keel asks whether to **push and open a draft PR**. Nothing leaves your machine before you say yes.
- **PR and CI:** after the push, a CI watcher reports failures; related ones get bounded fix cycles. When CI is green the PR is marked ready for you to merge (Gate 2).
- **Large features become stacked PRs.** Over `pr_max_lines` (500) or `pr_max_tasks` (5), the plan groups tasks into slices, each a small PR that is safe to merge on its own (it builds, its tests pass, and unfinished UI stays behind a flag or lands last). The feature is still built once, on one branch; the slices are branches cut at slice boundaries, and slice k's PR targets slice k-1's branch. Each slice is checked and reviewed on its own. Fixes go on the slice they belong to and are carried up the stack by a restack. You merge bottom-up; after each merge, `/k merged` rebases the rest onto the base, pushes them with `--force-with-lease` (the only forced push Keel makes, and only on its own slice branches), and retargets the next PR. The lease is the commit Keel itself last pushed: if anyone else committed to a slice branch (say, a reviewer's suggestion), the push stops instead of overwriting it. A restack is all-or-nothing: on a conflict, no branch or state changes.
- **Lessons.** Every fix (failed check, UI check, review blocker, CI failure, plan deviation) and every correction you make at Gate 1 can become a one-line rule. Keel proposes it during the run; after merge you choose which to keep, and they're added to the constitution or the module's context file, so every agent follows them next time.
- **Excuses to reject.** Each agent's instructions include a short table of the excuses it's likely to give for skipping a step ("the test is flaky", "close enough", "I'll fix it later") with the answer already written (after Addy Osmani's Agent Skills).

Roles are registered subagents with only the tools their job needs: research, planning and review agents never touch your repository; they can write only their own output into the Keel store.

## Tokens and cost

Every stage records the tokens this session and its subagents used, per model, read from Claude Code's own session transcripts (each reply counted once), and prices them with the `price_*` lines in `config.yaml` (USD per million tokens: input, 5-minute and 1-hour cache writes, cache reads, output; Haiku's long-prompt rate is applied above 100,000 tokens). `/k log <feature>` shows tokens and cost by stage and by model, and the push approval shows the total so far. On a Claude subscription this is the API-equivalent cost, not your bill. Needs `python3`; without it, usage is skipped and everything else works.

## Model routing

Judgment goes to the strongest model available to you, volume to the fastest. Each agent's frontmatter sets its model, and two `config.yaml` keys route by role without editing the plugin:

| Key | Roles | Default |
| --- | --- | --- |
| `model_design` | architect, planner, plan-checker, reviewer, bug-analyst | `sonnet` |
| `model_fix` | a builder on a high-risk task, or retrying after a failed check or CI | `sonnet` |

Agents otherwise run on: Sonnet (the `/k` orchestrator, researcher, builder, test-writer, archivist, spec-reader, ui-checker) and Haiku (context-loader, module-mapper, ticket-reader, ticket-writer). Verification and CI waiting are scripts (`keel-verify.sh`, `keel-ci-wait.sh`), not agents, so they cost no tokens. If a call fails because a model is unavailable or rate-limited (for example Opus on a plan that doesn't include it), Keel retries once on Sonnet and tells you. To use Opus, set `model_design: opus` and `model_fix: opus`.

## Keeping a run cheap

- Agents reply with a verdict and a few lines and keep detail in files; spec reader, researchers, planner, plan checker, architect, reviewers and archivist write their own output into the Keel store (a guard lets them write nowhere else), so nothing is retyped by the orchestrator.
- Waiting is quiet: the orchestrator launches CI watchers and background agents and acts once on the result, because every turn re-reads the whole conversation.
- Nothing runs twice: builders run only the narrowest build and tests; per-task checks are incremental; the clean `--rerun-tasks` run is for whole features and slices. Gradle runs use `--no-watch-fs`.
- Per-task reviewers are for high-risk, UI and deviating tasks; slice and holistic reviewers cover the rest.
- Merged stacked PRs aren't restacked when it would be cosmetic (merge-commit merges): the next PR is only retargeted, so no rewrite, push or new CI run.
- Research starts by proving the base branch builds (`baseline_cmd`), so a broken base surfaces before Gate 1, not halfway through Execute.

## Where things live

Nothing is written into your repository except code changes and commits on the feature's own branch.

```
~/.keel/repos/<repo-id>/          repo-id: the origin URL (or the folder name) plus a short hash of the clone's location; once a store exists for a clone its id sticks, so adding a remote later changes nothing
├── config.yaml                   stack, modules, commands, pool size
├── constitution.md               short project rules every agent follows, plus approved lessons
├── permissions.json              recommended Claude Code permissions (merge into your settings)
├── context/                      knowledge base (index.md + one file per module)
├── features/<ticket-or-name>/    e.g. proj-412-biometric-login; brief.md, state, lessons.tsv, and:
│   ├── plan/                     everything up to Gate 1: spec.md, sources/, context-load.md (ticket, context
│   │                             loaded, verified code findings), research/, decisions.md (what you decided
│   │                             and why), architect.md (options and design), planner.md (the plan Gate 1
│   │                             approves), checker.md (GO/NO-GO report), summary.md
│   └── implement/                after approval: implementation-state.md (task, slice, PR and CI status,
│                                 kept current automatically), evidence/ (files named <id>-<short-title>;
│                                 UI screenshots under evidence/ui/), review.md, review/, pr/
├── runs/<feature>.jsonl          run log
├── pool/                         lease markers and agent bindings
└── worktrees/wt-1 … wt-N         the worktree pool
```

## Worktree pool

One feature or bug fix = one branch (`keel/<feature>`) = one worktree = one PR. Creating a fresh worktree each time means a cold Gradle build, so Keel keeps a pool and lends a worktree to a feature only while code is being written:

- **Configured once:** `pool_size` in `config.yaml` is how many features can build at once. Each worktree runs its own Gradle daemon, so size it to your memory (2 on 16 GB, 3–4 on 32 GB+).
- **Created on demand:** the first `/k build` creates a worktree, copies `local.properties`, runs `warmup_cmd`, and optionally checks `baseline_cmd` passes on the base branch.
- **Leased per feature, released once committed:** Execute leases one worktree on the feature branch, builds every task there, and releases it after the whole-feature check. Commits live in the repository's shared `.git`, so releasing loses nothing. Review reads the branch without a worktree; review, refresh and CI fixes lease one again briefly. Ignored build directories are kept, so later builds are incremental.
- **Resumable:** if a build stops part-way, the feature keeps its worktree, and `/k build <feature>` gets the same one back and skips tasks already committed.
- **Full pool means come back later, not fail:** a `lease` on a full pool exits 75 and names the features holding the worktrees.
- **Work is never discarded:** a worktree with uncommitted or untracked changes is never handed out, reset or deleted. `release` refuses (exit 3) and `rescue` commits the work to a `keel/rescue/...` branch.
- **Abandoned leases recover themselves:** each task refreshes its lease, and a lease idle longer than `lease_ttl_minutes` is freed if the worktree is clean, and reported if it holds work.
- **Path guard:** a PreToolUse hook binds the leased worktree to the one agent working in it. Builders can't edit outside it, other agents can't edit it, and nobody edits an unleased one. `rebind` hands it to the next agent (builder, then test writer).
- `scripts/keel-pool.sh status | ensure <n> | lease <branch> [--from <ref>] | where <branch> | touch <wt> | release <wt> | rebind <wt> | rescue <wt> | reclaim | clean`
- `scripts/keel-branch.sh name <feature> | detect | commit <wt> <task-id> <title> | refresh <wt> | commits <feature> | push <feature> | sync-base` (`sync-base` fast-forwards the local base branch after merges on GitHub)
- `scripts/keel-context.sh stamp <file> <path>... | check <file> | check-all` (knowledge-base freshness)
- `scripts/keel-spec.sh refs <text> | add <feature> <file> | note <feature> <kind> <ref> | dir <feature>` (spec intake)
- `scripts/keel-usage.sh find-transcript <marker> | record <feature> <stage> <transcript>` (tokens and cost)
- `keel-pool.sh parallel <wt> on|off` lets a task's parallel builders share its worktree
- `scripts/keel-stack.sh plan | cut | list | branch | set-pr | mark-merged | restack | needs-restack | push` (stacked PRs)
- `scripts/keel-pr.sh edit-body <pr> <file> | set-base <pr> <branch> | state <pr> | ready <pr>` (PR edits through the REST API, since `gh pr edit` fails on repos with classic Projects)
- `scripts/keel-cfg.sh get <key> [default]` (read one value from the repo's config)
- `scripts/keel-verify.sh <wt> [--full] [--extra <cmd>]... [--out <file>]` (format, lint, build, tests without a model; PASS/FAIL report), `scripts/keel-ci-wait.sh <pr> [--record <feature> <key>]` (waits for CI, prints one verdict)
- `scripts/keel-accept.sh init | sync | verified | set | show | summary | gate` (the acceptance ledger)
- `scripts/keel-lessons.sh propose | list | apply | reject` (lessons)

These rules follow Kun Chen's [Treehouse](https://github.com/kunchenguid/treehouse) (dirty worktrees are never reused) and [Firstmate](https://github.com/kunchenguid/firstmate) (a full pool defers work instead of failing it), and the one-session-per-worktree practice in Claude Code's own worktree guidance.

## Android projects

- **Monorepos:** setup finds the Gradle project in a subfolder (`project_dir`), and every command runs from there. With no Gradle project found, there are no build or test commands, and every check fails rather than passing with nothing run.
- **Product flavours:** setup flags them; pick the variant (`/k setup` again with `--variant freeDebug`) and every task name follows (`testFreeDebugUnitTest`, `assembleFreeDebug`, `verifyRoborazziFreeDebug`, `installFreeDebug`).
- **Git-ignored files the build needs** (`local.properties`, `google-services.json`, secrets or keystore properties): listed in `copy_ignored` and copied into each pool worktree when it's created and every time it's leased.
- **Devices:** with several devices or emulators connected, set `device_serial`, or the UI check picks the first emulator and says so.
- **Instrumented tests** (`androidTest`) are left to CI: Keel doesn't compile or run them locally, prefers JVM tests, and says in the PR when a criterion is checked by CI.

## Running several features

**Recommended today: one plain terminal session per feature.** Open a Claude Code session in the repository for each feature and run `/k` there. This is the setup Keel is built and tested for.

```
# terminal 1                              # terminal 2
/k plan "add biometric login"             /k plan "fix crash on rotate #412"
/k build biometric-login                  /k build rotate-crash
```

Each feature leases its own warm worktree from the pool; a third feature on a pool of two is told which features hold the worktrees.

**Speed up every worktree with Gradle's build cache.** Add this to `~/.gradle/gradle.properties` (your home folder, not the repository):

```
org.gradle.caching=true
```

The local build cache is shared by every checkout on your machine, so a fresh worktree reuses compile outputs instead of rebuilding them. It doesn't carry over the configuration cache or incremental `build/` folders, which is why the warm pool is still faster.

### Session managers

Agent view and Conductor run several agent sessions side by side, each in its own worktree. Keel isn't integrated with either yet. If you run `/k` inside one, each session gets two worktrees (the manager's, left empty, plus Keel's pooled one), and the manager's own diff and PR views don't show Keel's work.

| | Agent view | Conductor |
| --- | --- | --- |
| What it is | Part of Claude Code (`claude agents`), research preview | Separate Mac app (conductor.build) |
| Worktrees | Its own, replaceable with a `WorktreeCreate` hook, so Keel's warm pool can plug in | Its own, under `~/conductor/workspaces/`; no documented way to supply them, so builds start cold |
| Agents | Claude Code | Claude Code, Codex, Cursor and others |
| Fit with Keel | Best: native plugins and hooks, nothing extra to install | Weaker: needs a hand-over step for its views to show the work |
| Setup | Included with Claude Code | A third-party app; check your employer's or client's tool policy before using it on their code |

**Recommended next step: agent view, once the worktree hook lands** (see the roadmap). Until then, stick to plain sessions. Use Conductor when you want to run plain agents without Keel, review diffs in an app, or mix agent vendors.

If the captain-and-crew mode is built, neither is needed: Keel dispatches and monitors its own workers, as Kun Chen's Firstmate does, and agent view becomes an optional dashboard.

## Run log

Every stage start and end, gate decision, revision, build or CI failure, task commit, review finding and escalation is appended to `runs/<feature>.jsonl`. `/k log` prints stage durations and event counts: the evidence for how the pipeline performs.

## Contributing to Keel itself

A pre-commit hook blocks commits containing terms from a private denylist kept outside the repo:

```
mkdir -p ~/.config/keel && $EDITOR ~/.config/keel/denylist.txt   # one term per line
git config core.hooksPath .githooks
```

## Roadmap

- **Next (verified throughput):** hooks that enforce format and lint after edits (the path-guard hook is done); token budgets per stage, using the usage log; reviewers split by dimension; model routing per task class; scripts for the remaining mechanical steps.
- **RIPER-5 alignment:** fuller Innovate and Review stages, mode enforcement through tool permissions, same commands and gates.
- **Agent view integration:** `WorktreeCreate` and `WorktreeRemove` hooks that hand out and return pool worktrees, so background sessions and `claude --worktree <feature>` run in a warm worktree on `keel/<feature>`; a hook that blocks pushing a `keel/*` branch until you approve; the path guard lets a session edit the worktree it lives in. The lease is held for the session's life, and deleting the session releases it (rescuing any uncommitted work).
- **Conductor hand-over (only if needed):** build in the warm pool, then fast-forward the Conductor workspace's branch to Keel's commits so its diff, PR and merge views show the feature.
- **Captain and crew:** `/k crew` runs one captain session you talk to. It dispatches each feature to a headless worker in its own tmux window, and a watcher wakes it when a worker needs you. Workers stop at plan approval, push approval and escalations; the captain batches those for you, and they stay your decisions. Also: a different-model reviewer, TDD at seams, pluggable trackers, golden-task evals of Keel itself.

## Influences

Keel is an original implementation. Its ideas draw on public work: RIPER-5 (Cursor community), Anthropic's Claude Code best practices and Boris Cherny's workflow (verification, compounding rules from mistakes, pre-allowed permissions), Addy Osmani's Agent Skills (anti-rationalization, small PRs), Peter Steinberger (small atomic commits, CLIs over MCP), Matt Van Horn (plan first unless it's a one-line change), Shann Holmberg (a shared, fed-back knowledge layer), stacked PRs (GitHub's gh-stack, Graphite), HumanLayer's research/plan/implement and context compaction, Matt Pocock's skills (grilling, tracer-bullet tickets), Superpowers (verification before completion, worktrees), Kun Chen's agent-crew practices, John Kim's Claude Code tips, GitHub spec-kit's constitution, and Google's Android skills.
