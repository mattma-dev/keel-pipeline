# Spec intake `[SPEC]`

Goal: one normalized spec, `FDIR/plan/spec.md`, from every source the user gave. Nothing is written into the repository; originals are never changed.

Let `S=${CLAUDE_PLUGIN_ROOT}/scripts` and `SD=$(bash $S/keel-spec.sh dir <feature>)`.

## 1. Gather the sources into `SD`
- **Prompt text** that carries requirements: write it to `SD/prompt.md` and `keel-spec.sh note <feature> prompt prompt.md`.
- **Files** (paths in the text, `--spec <file>`, or files attached to the message): `bash $S/keel-spec.sh add <feature> <path>` copies each into `SD`. For an attachment with no path on disk, save its content to `SD` and `note` it. The spec reader can read text, Markdown, PDFs and images; convert Word, PowerPoint and similar documents to text first (`textutil -convert txt` on macOS, or `pandoc`), saving the text next to the copy in `SD`, or ask the user for a PDF or text version.
- **GitHub issue** (`#123` or a link): `keel:ticket-reader` returns it as markdown; save it to `SD/github-<n>.md` and `note` it.
- **Jira key** or Jira link: use a connected Jira/Atlassian tool to fetch the issue with its acceptance criteria, comments and linked issues; save it to `SD/jira-<KEY>.md`. A key that turns out not to exist is ignored.
- **Figma link**: with a connected Figma tool, export each linked frame as an image into `SD/figma-<frame>.png` and save its notes. These are the design references the UI check compares against.
- **Confluence, Google Docs, Notion or other links**: use the matching connected tool, or WebFetch for public pages; save the text to `SD`.
- Anything that can't be read (no connector, private page, sign-in wall): `note` it with status `unreadable`, tell the user which source and what's needed (connect the app, or paste or attach the content), and ask whether to continue without it. Never guess its contents.

## 2. Normalize
Launch `keel:spec-reader` with `SD`, the output path `FDIR/plan/spec.md` (it writes the file itself), and the current `FDIR/plan/spec.md` if there is one. It replies with counts and the two lists below; don't copy the file. Log `keel-log.sh event <feature> spec read sources=<n>`.

Show the user the goal, the number of requirements and acceptance criteria, and the **Conflicts and gaps** and **Open questions** sections. Questions that block the plan go to Gate 1; don't stop here unless the spec is unusable.

## 3. A spec added to an existing feature
New sources merge into the existing `spec.md` (the spec reader keeps ids and lists **Changes since the last version**).
- Before Gate 1: carry on; the plan uses the updated spec.
- After Gate 1 is approved: show the changes and ask with AskUserQuestion: **Re-plan** (set `gate1` to `pending` and run Plan again, then Gate 1) or **Keep the approved plan** (the changes are recorded as out of scope for this feature).
