# Stack profile: Android

Read by the builder and test writer (and the conventions `keel-verify.sh` follows) when the repo's `stack` is `android`.
Project-specific rules live in the constitution; this file holds what is true of Android projects in general.

## Commands
Use the commands in the repo's `config.yaml` (`format_cmd`, `lint_cmd`, `build_cmd`, `test_cmd`).
Run them from the worktree root. Prefer narrowing to the touched modules when the task is small, e.g.
`./gradlew :feature:journal:testDebugUnitTest` instead of the whole suite, and run the full commands once before the PR.

## Layout
- Modules come from `settings.gradle(.kts)`; the config lists them under `modules`.
- Source sets: `src/main`, `src/test` (JVM unit tests), `src/androidTest` (instrumented: never compiled or run locally by Keel; CI checks them, and the PR says so).
- Commands run from `<worktree>/<project_dir>`; with product flavours, the config's `variant` (e.g. `freeDebug`) is in every task name.
- Version catalog: `gradle/libs.versions.toml`. Add dependencies there, never as inline coordinates, and only with approval (an "ask first" item).

## Implementation defaults (the constitution overrides these)
- Kotlin, coroutines and Flow; inject dispatchers rather than hard-coding them.
- Jetpack Compose for new UI; state hoisted into a ViewModel exposing `StateFlow`.
- Keep Android framework types out of domain code so it stays unit-testable.

## Tests
- JVM unit tests with JUnit and fakes over mocks where the codebase allows; Turbine for Flow if it's already a dependency.
- Each acceptance criterion in the task gets at least one test that would fail without the change.

## Official Android skills
If the `android-skills` plugin is installed (`/plugin marketplace add android/skills`, then
`/plugin install android-skills@android-skills`), let its skills guide the matching work:
testing setup, performance, navigation, security, the AGP 9 upgrade, R8 analysis and on-device AI.
They're Google's current guidance and take precedence over the defaults above.

## Gradle in Keel runs
- Add `--no-watch-fs` to every `./gradlew` call. The daemon's file watcher can miss edits made outside Gradle (a shell, git, an agent's file write) and answer `UP-TO-DATE` with the configuration cache "reused".
- Don't combine `clean` with other tasks in one call unless the build copes with it: file-tree based tasks (Spotless, detekt) must prune `build/`, `.gradle/` and `.kotlin/` from their file trees, or they race with `clean`.
- Per-task checks are incremental. Whole-feature and slice checks are `clean` first, then `--rerun-tasks`.
- A bumped template dependency that fails `checkDebugAarMetadata` needs a higher compileSdk: stop and ask rather than disabling the check.
