# Constitution: {{REPO_ID}}

Short, always-on rules for this repository. Every Keel agent reads this file.
Keep it under 40 lines: guarantees belong in hooks and tests, not here.

## Architecture
- DI framework: (e.g. Hilt / Dagger 2 / Koin / none)
- UI: (e.g. Jetpack Compose only / Views / mixed)
- State and async: (e.g. ViewModel + StateFlow, coroutines with injected dispatchers)

## Conventions
- One feature or bug fix = one branch ({{BRANCH_PREFIX}}/<feature>) = one PR; one commit per task, "<task-id>: <title>"
- Ticket references: (e.g. TODOs must reference a ticket key)
- Banned patterns: (e.g. no wildcard imports, no GlobalScope)

## Escalation rules
- Auto-fix: formatting, lint findings, failing unit tests in files the task touched
- Ask first: new dependencies, public API changes, database migrations, anything outside the plan
- Never: push to the base branch, merge a PR, delete branches you didn't create, disable tests or lint rules
