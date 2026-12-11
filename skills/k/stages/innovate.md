# Stage: Innovate `[INNOVATE]`

Goal: choose the approach before planning details. Output: `FDIR/plan/architect.md` (follow `${CLAUDE_PLUGIN_ROOT}/templates/plan/architect.md`: options, the chosen technical design, risks).

1. **Decide whether to skip.** Skip Innovate (set state `innovate=skipped`) when the change is small and the approach is obvious: you could describe the whole diff in one or two sentences, or it follows an existing pattern exactly. Say why you skipped it. Don't skip if the user typed `i` explicitly.
2. **Generate options.** Use `keel:architect` with `FDIR/plan/context-load.md`, the brief, `FDIR/plan/spec.md` if present, and the constitution. Ask for 2–3 genuinely different approaches, each with: summary, files affected, trade-offs (complexity, risk, testability, consistency with existing patterns), and a recommendation.
3. **`FDIR/plan/architect.md`** holds the options and the recommended one: give `keel:architect` that output path and let it write the file. Its reply is the recommendation and one line per option. Don't ask the user to choose here: when the options differ materially, the choice is one of the grill questions at the start of Plan; otherwise the recommendation is assumed and shown at Gate 1.
