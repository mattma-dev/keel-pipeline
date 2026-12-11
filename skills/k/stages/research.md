# Stage: Research `[RESEARCH]`

Goal: understand the code the brief touches, without changing anything. Output: `FDIR/plan/context-load.md` (compact) and updated permanent context in `<store>/context/`.

0. **Baseline.** The base branch must build before a feature is planned on it. Run `bash ${CLAUDE_PLUGIN_ROOT}/scripts/keel-pool.sh ensure 1` once (it creates a pool worktree, warms it up and runs the config's `baseline_cmd`; later runs are instant). If it fails with "baseline check failed", tell the user and stop: fixing the base is a decision for them, and it's far cheaper now than halfway through Execute. Skip when `baseline_cmd` is empty.
1. **Load existing context, and check its age.** Run `bash ${CLAUDE_PLUGIN_ROOT}/scripts/keel-context.sh check-all`: it marks every knowledge-base file fresh or stale (too old, or too much code changed since it was written). Then use the `keel:context-loader` agent with the brief, `<store>/context/index.md` and that output. It returns which fresh context files are relevant, which relevant ones are stale, and which areas have no context yet. **Stale context is never used as fact:** treat it as a gap, so its module is researched again.
2. **Use the spec, if there is one.** `FDIR/plan/spec.md` (from spec intake) goes to every agent below along with the brief.
3. **Map the modules.** Use `keel:module-mapper` with the brief, the spec, the `modules` list from config, and the context loader's gaps and stale modules. It returns the 1–4 modules worth researching and why.
4. **Research in parallel.** Launch one `keel:researcher` per module from step 3, all in a single message so they run concurrently. Give each: the brief, its module path, and any existing context file for it, marked "previous notes, possibly out of date: verify against the code" if it's stale. Give each the output path `FDIR/plan/research/<module-slug>.md`; it writes its findings there and replies with 3 to 5 lines.
5. **Compact.** Build `FDIR/plan/context-load.md`, at most about 150 lines, following `${CLAUDE_PLUGIN_ROOT}/templates/plan/context-load.md` (ticket, context files loaded, verified codebase findings with file:line, flow, gaps), from the researchers' files (read them; assemble the shared parts with `cat` or write only the short connecting text yourself, and don't retype what they wrote):
   - What the brief needs, in one paragraph.
   - Relevant files and symbols, with paths and line ranges.
   - How data and control flow through them.
   - Existing patterns to follow, with one example file each.
   - Risks, unknowns and open questions.
   Then stamp it: `bash ${CLAUDE_PLUGIN_ROOT}/scripts/keel-context.sh stamp FDIR/plan/context-load.md <module path> [<module path> ...]` with the repo-relative paths of the modules researched (e.g. `feature/journal core/data`).
6. **Grow the knowledge base.** For each module researched, create or update `<store>/context/<module-slug>.md` with durable facts only (structure, patterns, constraints, a Coverage section listing what is and isn't documented). Rewrite a stale file from the new findings rather than appending to it. Stamp each one with `keel-context.sh stamp <file> <module path>`, which records when it was written and the base-branch commit it describes. Add or update its row in `<store>/context/index.md` with keywords and the date.

Keep your own context lean: the researchers read files; you only read their findings.
