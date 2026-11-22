# Server panel services implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Source Files, Git, SSH, Ports, Snippets and host Activity through the persistent Ibudo server while preserving native workflows.

**Architecture:** Extend the existing per-user Go process with a service API over its private Unix socket, separate from terminal attachments. Native stores retain presentation state and consume server-bound results. Introduce a persistent installation identity while preserving the existing process identity used by shell integration.

**Tech Stack:** Go, Swift 6, AppKit/SwiftUI, Ghostty, SQLite, OpenSSH.

**Source Spec:** [IBD-4](https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/ljga3rz9tbu8hrp6n1ac98xe). Current product decisions below supersede the older proposal to retire managed SSH.

## Boundaries

- Branch `feat/server-panel-services` in the existing checkout. No new worktree.
- Existing production sessions and user files remain intact. GUI acceptance uses actual IbudoDebug, disposable fixture paths, and the existing `mini` managed SSH profile. The user confirms exclusive agent use of IbudoDebug and permits freely opening/closing/restarting its app/helper. Preserve unrelated remote jobs and data.
- Implement and verify on macOS. Future Linux support informs server ownership: do not add a server-driven Swift companion or macOS-only core. Linux adapters, packaging and parity tests are deferred. Remote connection management and Linux installation remain IBD-5 and IBD-6. Shared workspace/layout persistence is a separate migration; retain the current GUI restore writer until that migration exists.
- Native focus, expanded nodes, scroll position, clipboard and appearance remain client-owned.
- Never interpret an unavailable server or stale SSH context as permission to execute locally.
- Preserve the existing terminal protocol, replay, pane close and reset semantics.
- Do not expose arbitrary shell execution as a panel API. Typed service operations own validation, bounds and cancellation.

## Ownership map

- Modify `TerminalServer/main.go`: dispatch unattached service requests, retain existing terminal behavior.
- Create `TerminalServer/host_*.go`: identity, service envelope, domain services and tests.
- Create `IbudoCore/Server/`: server/resource identities and wire-independent contracts.
- Create `IbudoServices/Server/`: bounded asynchronous Unix transport and typed adapters.
- Modify `Ibudo/RuntimeComposition/`: wire production services through the server while retaining injectable test dependencies.
- Modify `Ibudo/FileTree`, `Ibudo/FilePreview`, `Ibudo/FileSearch`, `IbudoServices/FileWatch`: remove production host I/O from the viewer path.
- Modify `Ibudo/Git`, `IbudoServices/Git`, and GitHub composition: bind operations and refresh to a server.
- Discovery `RemoteHelpers/ibudo-remote/internal/{remotefs,remotegit,remotegithub}`: reuse cohesive implementations; these are Go internal packages in another module, so extracting shared packages requires build/fingerprint updates.
- Discovery `IbudoStorage/SSH`, `IbudoTerminalRuntime/SSH`, SSH composition: preserve credential boundaries and profile IDs during ownership migration.
- Modify `IbudoServices/Ports` and Ports presentation: server scanner and host-aware opening policy.
- Test `SwiftPMTests/IbudoCoreSwiftPMTests`, `SwiftPMTests/IbudoServicesSwiftPMTests`, appropriate Xcode component suites, and Go package tests.
- Regenerate `Ibudo.xcodeproj` using project.yml directory membership after adding Swift sources.

## IBD-8: server service foundation

Implement a service request/response envelope independent of terminal viewers. Use one request per service connection initially, with a bounded response and explicit timeout. Disconnect cancels a read; accepted mutations introduced later have independent job ownership and queryable receipts. Do not automatically retry mutations.

The service handshake reports a persistent installation ID, process epoch, service protocol version, host information and supported methods. A subsequent request carries expected installation/epoch and an opaque request ID. The response echoes identity and request ID. Validate all of these before publishing results. Identity corruption fails startup rather than silently assigning a new installation.

Retain terminal protocol v2 and its existing serverID meaning. A new service protocol version negotiates independently. Use an explicit service connection mode on the existing private socket, with no terminal attachment or creation. Service responses cannot enter the terminal replay queue of an attached viewer.

Provide a bounded change-wait operation based on a server revision. Cursors survive successful short-lived request connections within an epoch. An epoch change or synchronization gap requires fresh reads. Domain adapters will own subscriptions and invalidation detail as they migrate.

An already-running terminal-only v2 server returns a bounded unsupported-service error. Preserve its terminals; never restart automatically or fall back to local host I/O. The existing explicit update flow remains responsible for replacement. Verify successive wait connections and the old-server response.

Evidence: Go tests for stable identity across process replacement, corrupt identity refusal, mismatched identities, unattached requests, cancellation, bounded envelopes and unchanged terminal dispatch; SwiftPM tests for partial framing, mismatches, timeouts and cancellation; actual IbudoDebug launch/terminal smoke after build. Sol review before completion.

## IBD-9: Files

Move tree listing and preview reads first, followed by search and watching within this task. Server canonicalizes paths and preserves existing symlink/root behavior. Preserve byte and entry limits, filtering, sorting and truncated-file behavior. Native image/Quick Look rendering may use a leased local cache of server-fetched bytes; the original host path must not be opened locally by the renderer.

Replace production local readers and watchers, including existence checks in action routing. Preserve injected local implementations for focused tests only where useful. Keep managed SSH behavior until its migration and preserve source-generation checks.

Evidence: service tests and existing Files component tests; actual IbudoDebug tree navigation, text/image preview, search, external refresh, reconnect, originating pane closure and unavailability with a disposable fixture. Verify host reads through the service boundary, not merely a matching visual result. Sol review, commit and memory/Kaneo update.

## IBD-10: Git

Reuse existing repository binding and remote command contracts where possible. Execute Git and repository file access on the server, with repository-scoped mutation serialization and operation IDs/status. A lost response must produce a queryable outcome or explicit unknown state, never automatic re-execution. Keep rendering and diff presentation native.

Move watcher ownership and route GitHub host environment/auth consistently. Retain existing stage/hunk/conflict safeguards and stale-result checks. No new global Git config or credential migration.

Evidence: Go race tests, focused Git/GitHub SwiftPM/component suites, and actual IbudoDebug status/diff/stage/unstage plus representative branch/stash/conflict operations in disposable repositories. Verify index/worktree effects directly. Sol review, commit and memory/Kaneo update.

## IBD-11: managed SSH

Preserve existing managed SSH profiles and IDs. B opening A's profile starts SSH on A with A's environment, keys and available agent, even with A's GUI closed. Move connection/process/helper lifetime to the persistent Go server. Do not convert managed SSH profiles into remote Ibudo connections or require installing the persistent Ibudo server on SSH targets.

Bridge existing profile records without copying stores or adding cross-machine synchronization. Preserve the current schema and coordinate database initialization with the GUI bootstrapper; the service must not race migrations or recovery. Native Swift remains the client UI and local protected-credential adapter, not a server-driven service host.

Protected Keychain assistance is local to the owning installation. Remote viewers cannot retrieve, insert or manage the owner's protected Keychain credentials. Enforce the boundary in API and UI. Retain keys/agent and ordinary interactive SSH input. If protected credentials are required, show a clear local-authentication-required state; never export secrets, weaken user presence or proxy biometric approval. Preserve local same-owner assistance. Closing/detaching a viewer must not destroy the server-owned connection; explicit disconnect remains an operation on its owner.

Evidence: profile CRUD/import/credential/lifecycle coverage, actual IbudoDebug existing-profile connect and cwd/Files/Git/transfer checks, quit/reconnect contract and preserved profiles. Sol review, commit and memory/Kaneo update.

## IBD-12: Ports

Use the server for listener/process discovery. Preserve existing local parser/presentation semantics where possible. Include owning host identity. Remote localhost opening is unavailable unless an explicit access route exists; do not create a forwarding feature in this task.

Evidence: scanner/transport tests and actual IbudoDebug refresh/copy/open against a disposable local listener. Sol review, commit and memory/Kaneo update.

## IBD-13: Snippets

Server-own canonical snippet data with typed CRUD, preserving IDs/content and existing insertion behavior. Reuse the existing snippet schema and data in place; coordinate bootstrap ownership and writes with the existing database. Do not introduce new canonical stores or a data migration just for transport. Native selection, search presentation and insertion targeting stay client-side; no implicit host fallback. Verify concurrent revisions, reconnect, and actual IbudoDebug create/edit/search/insert using disposable snippets. Sol review, commit and memory/Kaneo update.

## IBD-14: Activity

Server-own host/session operation events and their history; keep native UI diagnostics explicitly client-attributed. Reuse existing event storage and attention contracts. Preserve current history in place, and deduplicate reconnect/history delivery by event identity. Verify ordering, filters, details, attention, retention and secret exclusion with service/client tests and actual IbudoDebug acceptance. Sol review, commit and memory/Kaneo update.

## Verification and completion policy

- Go: `just terminal-server-test` and `just terminal-server-lint`; remote-helper tests/freshness if shared helper code changes.
- Pure Swift: focused `swift test --filter <Suite>` without coverage; full relevant target suites where warranted.
- Xcode: shared DerivedData from justfile, `-enableCodeCoverage NO`, serial workers. Use `just focused-test <scheme> <selector>` and build-for-testing/test-without-building for unchanged reruns.
- Swift changes: repository-wide `swiftlint lint --no-cache --only-rule file_length` must exit 0, with no error-level violations.
- Regenerate with `just generate` after membership changes; build actual IbudoDebug before GUI acceptance.
- Each milestone receives a fresh Sol review. Fix material findings, verify, then request a fresh review where changes warrant it. Preserve documented evidence for any rebuttal.
- Record commands, results, native acceptance and limits in `docs/reports/2026-11-12-server-panel-services.md` as milestones complete.
- Commit only coherent verified milestones using conventional commits. No push/merge is implied.
- After each completed task, search/update or create its Basic Memory note, read back its UUID/content, link it from Kaneo, and mark done only when its checklist is verified.
- Final acceptance reruns the cross-panel local and managed SSH workflow in actual IbudoDebug. Preserve production sessions; remove only fixtures created and identified for this work.
