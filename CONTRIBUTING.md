# Contributing to ibùdó

Thanks for taking the time to contribute. This guide covers bug reports, local setup, and what to run before opening a pull request.

## Reporting bugs

Open a [bug report](https://github.com/the-asylcreek-s/ibudo/issues/new?template=bug_report.yml) and include:

- Your version details. Open **About ibùdó** from the app menu and click the version line to copy the app version, server version, and macOS version to your clipboard.
- Clear steps to reproduce the problem.
- What happened and what you expected instead.
- Relevant diagnostics or logs when helpful:
  - **Diagnostics report.** Open the **Activity** sidebar panel, switch to **Diagnostics**, and click **Copy report**.
  - **Trace logs.** `~/Library/Logs/Ibudo/runtime.trace.ndjson` and `~/Library/Logs/Ibudo/services.trace.ndjson`.
  - **Server log.** `~/Library/Application Support/Ibudo/server/server.log` (for terminal server startup or connection issues).
  - **Crash reports.** `~/Library/Logs/DiagnosticReports/Ibudo-*.ips` (for crashes).

Check logs for private paths or hostnames before attaching them to a public issue.

For security issues, do not open a public issue. See [SECURITY.md](SECURITY.md).

## Proposing larger changes

For new features or architectural changes, open an issue first so we can agree on scope before you spend time on an implementation. Small fixes, documentation improvements, and well-scoped bug fixes can go straight to a pull request.

## Development setup

### Prerequisites

- macOS 26.0+ on Apple Silicon (`arm64`)
- Xcode with the Metal toolchain installed
- Go 1.26+
- `just` and `xcodegen` (`brew install just xcodegen`)
- `swiftlint` and `swift-format` (for formatting and lint checks)

### Building and running

```sh
# Generate the Xcode project (also builds GhosttyKit and the terminal server)
just generate

# Build and launch the Release-configured local app
just run

# Build and run the Debug app (uses ~/.ibudo/integrations/dev/ibudo.nvim)
just run-debug-app
```

If you add, move, or remove files tracked by the Xcode project, update `project.yml` when needed and run `just generate`.

## Running checks and tests

Run the suites relevant to your change before opening a pull request:

```sh
# Swift formatting and lint checks
just check

# Pure SwiftPM unit tests
just swiftpm-test

# Go terminal server and remote helper tests
just terminal-server-lint
just terminal-server-test
just remote-helper-lint
just remote-helper-test

# Xcode unit and component tests
just unit-test
just component-test

# Hosted app integration tests (runs serially against IbudoDebug.app)
just integration-test
```

Before landing test changes, verify they pass in a clean environment without personal dotfiles or tools:

```sh
just fresh-mac-test
```

To run the full verification pass:

```sh
just verify
```

### Guidelines for changes

- Keep changes focused and avoid unrelated edits.
- Put pure Swift unit tests in `SwiftPMTests/` when they do not need AppKit or the app host. Reserve `IbudoIntegrationTests` for tests that require the hosted app.
- Tests must pass on a stock Mac with only Xcode, Go, and this repository. Do not rely on tools or configuration in `$HOME`.
- Keep SwiftLint `file_length` error-free (`swiftlint lint --no-cache --only-rule file_length`).

## Pull requests

1. Branch off `main` and open your pull request against `main`.
2. Describe what changed, why, and which checks you ran.
3. Keep commits clean and easy to review.
