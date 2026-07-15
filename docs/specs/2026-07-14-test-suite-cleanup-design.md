# Test Suite Cleanup Design

## Goal

Reduce duplicated execution and maintenance cost, remove timing-dependent test behavior, and align each test with the cheapest tier that can prove its contract without reducing behavioral coverage.

## Scope

- Remove accidental duplicate target membership and tests whose assertions are already subsumed by stronger focused coverage.
- Consolidate structurally identical cases into parameterized or table-driven tests while preserving each named input and expected outcome.
- Replace fixed sleeps, elapsed-time thresholds, run-loop settling, and silent polling with explicit readiness, release, completion, quiescence, or injected-time seams.
- Keep real process, socket, filesystem-watcher, app-bundle, rendering, and inspection checks, but run them only in tiers or explicit recipes that provide the required environment.
- Replace SwiftUI reflection and fake-only UI assertions with explicit routing contracts or host-backed assertions appropriate to the behavior.

## Tier Contract

- SwiftPM proves deterministic pure-module behavior and isolated service behavior that does not depend on live OS processes, sockets, or global UI state.
- Unit tests prove unhosted deterministic AppShell and model behavior.
- Component tests compile application sources and prove runtime behavior without `IbudoDebug.app`, including AppKit contracts that do not construct global window-hosting state.
- Integration tests retain behavior that requires the hosted app bundle or safely constructs `NSWindow`/`NSHostingView` under the app host.
- Environment tests own opt-in checks that inspect external watcher or SQLite state.
- Opt-in recipes own destructive inspection artifacts and real watcher smoke coverage.

## Behavioral Preservation

- Every distinct decision-table input remains covered after consolidation.
- Async negative cases still prove that forbidden work never starts; they do so after deterministic quiescence rather than a guessed delay.
- Nonblocking contracts prove return-before-release instead of return-before-wall-clock-deadline.
- Timeout and staleness contracts use controllable time or synchronization rather than scheduler timing.
- Test-only seams must remain narrow and must not change product behavior.

## Non-goals

- No product feature changes.
- No broad production refactor beyond the smallest seam needed to make a currently timing-dependent contract deterministic.
- No removal of semantically distinct boundary, lifecycle, overload, or dependency-direction tests merely because their setup is similar.

## Acceptance

- No test source is unintentionally compiled into more than one routine Xcode tier.
- Confirmed duplicate declarations are removed and repetitive matrices are consolidated.
- Identified fixed sleeps, elapsed-time assertions, `AnyView` reflection, and fake-only browser run-loop assertions are removed or replaced.
- Live process/socket/watcher and inspection tests are assigned to explicit non-pure tiers or recipes.
- Formatting, generation, lint, SwiftPM, unit, component, integration, environment, watcher smoke, and both SQLite inspection recipes complete successfully.
