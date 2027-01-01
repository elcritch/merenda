# Repository Guidelines

## Project Structure & Modules
- `src/`: Core library modules for the project.
- `tests/`: Unit tests using Nim's `unittest` plus a `config.nims` that enables ARC/threads and debug flags.
- `apps/`: Complete applications built on Merenda, one folder each, such as `apps/fixpoint/`. Keep an app's non-GUI logic, such as parsing, in a subfolder like `parsing/` so tests can import it without the GUI.
- Root files: `merenda.nimble` (package manifest), `README.md` (usage), `CHANGES.md` (history).

## README Scope

- Keep `README.md` a high-level introduction: what Merenda offers, how to try it, illustrative code examples, and links to further guides.
- Preserve the code examples, screenshots, and useful explanations that show how to build apps with Merenda. Several substantial examples belong in a high-level introduction; do not replace them with links or remove them just to shorten the README.
- Make focused edits to remove distracting details. Do not impose a line-count target or broadly rewrite and compress useful content unless the user asks for that scope.
- Do not add extraneous implementation details, dependency internals (such as OpenParser adapters), exhaustive API explanations, debugging procedures, or release history to the README. Put those in focused `docs/` guides, examples, or `CHANGES.md`, and link only when useful to someone getting started.
- Feature additions do not automatically need a README paragraph; mention them only when they materially help users understand or try the project.

## Build, Test, and Development
- Install deps (atlas workspace): `atlas install -tuk` (ensure `atlas` is installed and configured for your environment). *Never* use Nimble - it's horrible. *Always* use Atlas and it's `deps/` folder and `nim.cfg` file to see paths. Don't use atlas lock files.
- Use `atlas link --only` when linking a local dependency; do not use filesystem symlinks for dependencies.
- Ask the user before modifying dependency source code to fix an issue, including when the dependency is maintained in a fork.
- When modifying the NimKit dynamic library, prefer runtime configuration such as `getEnv` over compile-time defines for configurable behavior. Compile-time defines create additional IC configurations and slow dynamic-library builds. Tests and programs may use compile-time flags.
- Use `nim c` for local development builds and testing by default. Use `-r` to run the compiled program, and run `atlas-run build` or `atlas-run tests` with their default backend. Use `nim ic` or `--backend:ic` only when asked for incremental compilation. Leave CI's compiler backend unchanged.
- `nim test` runs the non-integration suites and `nim integration` the full suite, including integration tests. Both tasks use `atlas-run tests` with its default backend and detect unittest failures.
- For focused test selections, use `atlas-run tests [test-selections]`. Selectors match as `foo` -> `tests/tfoo*.nim`, `foo.nim` -> `tests/tfoo.nim`, and `examples/foo*.nim` -> `examples/foo*.nim`. Let `atlas-run` choose the nimcache location; do not pass `--nimcache`. Do not adjust the `--jobs` count.
- Compile the example bundle with `atlas-run tests --compile-only examples/all_compile.nim`; do not run `examples/all_compile.nim` as a test.
- Use the [Merenda dev-control MCP server](docs/dev-control.md#mcp-server) for native app inspection, renderer screenshots, input automation, and CSS reloads. Read [docs/dev-control.md](docs/dev-control.md) before capturing live screenshots.
  - Build the app with `-d:merenda.devControl` and launch it with `MERENDA_DEV_CONTROL=1 MERENDA_BACKGROUND=1`. The second setting keeps its windows off the screen and out of focus.
  - Use `merenda_apps` to find the running app, then `merenda_windows` with its PID to identify the target window.
- Execute a single test locally using `nim c`:
  - `nim c -r tests/ttransfer.nim`
  - `nim c -r -d:debug tests/ttransfer.nim`

## Coding Style & Naming
- Indentation: 2 spaces; no tabs.
- Never use `ensureXYZ` naming. Name procedures for the action they perform, such as `refreshArrangement` or `initCache`.
- Formatting: run `nph src/*.nim` and format any touched test files.
- Wrap short `if`/`else` expressions that produce a value in parentheses, such as `result = (if bodies.len > 0: bodies[0] else: node)`. Without them, `nph` splits each branch onto its own line.
- Rely on Nim's zero-initialization for default result values. For example, a `bool` result already defaults to `false`, so do not assign `result = false` or return a final explicit `false` unless the branch needs to make that value clear or override earlier state.

## NimKit Coding Rules
- Keep geometry, color, event, and option data as plain Nim value types (`object`, enums, sets). Do not wrap scalar widget state in `ref object` or `Sigil`.
- Use `ref object` for identity-bearing GUI objects only: applications, windows, views, controls, widgets, responders, native handles, and target/action objects.
- Use plain fields for internal widget state such as frame, bounds, title, enabled, highlighted, state, text, colors, and flags. Only use `Sigil` when a property is actually observed, bound, or participates in a reactive graph.
- Keep mutation procs when setting a field has side effects such as display invalidation, responder updates, native window updates, or parent/child bookkeeping.
- Avoid subclass checks in shared control flow when behavior belongs to a specific document or widget. Prefer a narrow callback or protocol hook; use a type check when the behavior truly depends on the concrete type.
- For callback-like behavior, prefer a protocol method on a delegate or responder held through a weak `BackRef`. Let the delegate's owner manage its lifetime. Use closures for scoped callbacks with an explicit lifetime.
- Keep proc-based getter/setter boundaries for properties that may need swizzling, overriding, validation, layout hooks, or instrumentation to modify core GUI behavior. Use plain backing storage behind those procs; do not bypass the proc boundary just to expose fields. Do not add getter/setter pairs only for compatibility when direct Nim access is clearer and no future hook point is expected.
- For NimKit property APIs, prefer Nim assignment setters like `foo=` only for single-argument property updates, with the implementation body directly in that proc. More complex setters should keep a descriptive proc name unless an indexed assignment shape like `foo[]=` naturally fits. Avoid duplicated public `setFoo` wrappers unless the setter is specifically part of a protocol or selector-style API surface.

## Testing Guidelines
- Framework: `unittest` with descriptive `suite` and `test` names.
- Review each added or changed test for its long-term value. Identify the behavior or regression it would catch beyond existing coverage. Drop redundant or marginal tests once they have served their purpose as one-time verification.
- NimKit tests belong in `tests/nimkit/` and must be imported by the shared `tests/tnimkit.nim` runner.
- Tekton tests belong in `tests/tekton/` and must be imported by the shared `tests/ttekton.nim` runner.
- App tests belong in `tests/apps/` and must be imported by the shared `tests/tapps.nim` runner.
- Cross-component tests and tests requiring process isolation belong in `tests/integrations/` and must be imported by the shared `tests/tintegrations.nim` runner.
- Do not add a separate top-level `tests/t*.nim` runner for an individual NimKit, Tekton, or integration test. Separate runners recompile large dependency graphs and slow focused and full test runs.
- Use another top-level test only when it cannot safely share any common runner because it requires conflicting compiler settings, stronger process isolation, or another documented incompatibility.
- Event-driven and asynchronous tests must wait for an observable condition with an explicit monotonic deadline. Use a cap of about 60 seconds unless the behavior has a documented reason to need longer, and assert the condition after the deadline so timeouts fail visibly.
- While waiting for GUI, Sigil, watcher, or worker results, pump the owning event loop non-blockingly and use only a short sleep between polls. Establish and assert required subscriptions or readiness before triggering the event. Do not use a fixed sleep as a substitute for readiness.
- Test runners import `tests/support/backgroundwindows` first so native windows do not appear or take focus on the desktop. See [docs/dev-control.md](docs/dev-control.md#background-windows).
- Keep process lifecycle coverage in focused integration tests. Do not start unrelated shells or other long-lived processes in shared component tests, and always terminate and reap child processes during teardown.
- Requirements: CI (`atlas-run tests`) must pass; include tests for new behavior and update `README.md`/`CHANGES.md` as needed.

## Security & Configuration Tips
- GC: library requires ARC/ORC (`--mm:arc` or `--mm:orc` or `--mm:atomicArc`); enforced in `sigils.nim`.
