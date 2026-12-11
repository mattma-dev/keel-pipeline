# Quick path `[FIX]`: `/k fix "<small change>"`

For changes small enough that the full pipeline is overhead: a bug fix, a copy change, a small refactor. Same checks, same review, same push approval; less research and a one-task plan.

**Small means all of:** one module, about 100 changed lines or fewer, low risk, and no new dependencies, public API changes, database migrations or new screens. If any of these doesn't hold, or turns out not to while planning, say why and switch to the full path (`/k plan`), keeping what was done so far (spec, research). Don't squeeze a big change through the quick path.

Set `keel-state.sh set <feature> lane quick`, then:

1. **Spec**, if any source was given (`spec.md`), as usual.
2. **Research, short.** For a bug, `keel:bug-analyst` confirms or refutes the root cause against the code. Otherwise `keel:module-mapper` picks the one module and a single `keel:researcher` reads it. Write `FDIR/plan/context-load.md` in under 40 lines and stamp it. Skip the knowledge-base update.
3. **Innovate** is skipped.
4. **Plan: one task.** `keel:planner` writes one task with its checklist, acceptance criteria (for a bug: a test that fails before the fix and passes after), verification, and UI flag. Skip the plan checker. **Gate 1, short:** show the task in a few lines and ask **Approve**, **Use the full path**, or **Stop**. Approve runs `keel-state.sh approve-plan <feature>` and continues straight to Execute.
5. **Execute** as usual, for the one task (tests, verification run, UI check if it touches UI, commit). No whole-feature check: it's the same as the task check.
6. **Review:** one `keel:reviewer` on the commit; the holistic pass is skipped. Blockers are fixed as usual; the branch is refreshed from the base.
7. **Push approval, PR, CI, Gate 2:** exactly as usual (`ship.md`).

Lessons and token tracking work as on the full path.
