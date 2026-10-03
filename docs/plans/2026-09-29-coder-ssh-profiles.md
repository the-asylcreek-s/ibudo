# Coder SSH profile support implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Connect an ordinary saved Ibudo SSH profile to a Coder workspace and run the existing terminal, remote helper, shell integration, directory tracking, and remote files through its private authenticated connection.

**Architecture:** Ordinary profile connections use system OpenSSH configuration. Explicit saved profile settings override configuration; unset settings inherit. Extend the typed profile with five additional standard options. Preserve private master ownership and prohibit helper fallback authentication.

**Tech Stack:** Swift, SwiftUI, SQLite/GRDB, system OpenSSH, Swift Testing, XCTest, XcodeGen.

**Source Spec:** User correction: no separate loading or snapshot-resolution workflow, no Coder-specific connection type. Remove configuration isolation from the initial profile connection. Test newly created Coder and `mini` profiles through the same existing flow.

## Constraints

- Work in `/Users/asyl/Documents/ibudo` on `main`, explicitly authorized by the user. Do not commit feature changes without a further request. The earlier shell change is committed separately.
- Add only `ProxyCommand`, `ConnectTimeout`, `StrictHostKeyChecking`, `UserKnownHostsFile`, and `LogLevel`; no new profile type, Coder transport, arbitrary option bag, or general SSH config interpreter.
- Preserve decoding of old persisted profiles and session snapshots. Keep unset ports unset rather than manufacturing an explicit port override. Zero is a valid connection timeout.
- OpenSSH evaluates `Host`, `Include`, and `Match` during the ordinary connection. Do not implement a configuration interpreter or a separate `ssh -G` loading workflow.
- Keep existing literal config import and manual profile editing. Do not move the rejected loading button into another screen or execute resolution while editing.
- Proxy commands are executable local configuration. Extend the existing executable-setting confirmation pattern where needed; never log commands, hostnames, paths, identities, credentials, or raw subprocess output.
- Existing master-only authentication and helper fail-closed behavior remain intact. Do not change host-trust settings globally.
- Follow repository instructions: shared DerivedData from justfile, serial Xcode tests with `-enableCodeCoverage NO`, pure tests in SwiftPM, generation after file membership changes, repository-wide `swiftlint lint --no-cache --only-rule file_length` passing with no errors.
- No builds in temporary directories. Preserve existing app state. Live testing is authorized in IbudoDebug against the Coder workspace alias and `mini`, including ordinary helper bootstrap. Create both profiles from scratch. Preserve workspace autostart configuration.

## Task 1: Typed profile settings and SSH runtime

Modify Core SSH options, drafts, recovery/command codecs, launch snapshots and Storage migrations/codecs/fingerprints to carry the five optional fields coherently. Use small typed enums for strict host checking and log level and bounded validation for text/timeout. Retain compatibility for old data. Extend initial SSH argv and static literal config import to include supported options. Helper channels must use the private master and cannot independently execute the proxy or authenticate.

Evidence: focused SwiftPM tests for validation, legacy decode, persistence/migration/update/recovery, literal import, argv, and helper isolation. Run the file-length gate. Review specification then quality before proceeding.

## Task 2: Standard configuration inheritance and editor correction

Remove the added Load from SSH config UI, resolver, subprocess runner, callback plumbing, resolver-only tests, and telemetry. Keep the five optional Advanced settings in the ordinary editor. The initial master and interactive terminal session read normal SSH configuration; helper, check, and close commands retain `-F /dev/null` isolation. The terminal session uses only the private master socket, disables fallback proxy and local-command execution, and clears configured forwardings. Ensure omitted username and port inherit configuration, explicit values override, and legacy snapshot decoding remains compatible.

Use existing allowlisted connection traces and Activity events. Record observed connection, helper, cwd, and Files results without logging private configuration or raw commands. Do not keep observability for the removed workflow.

Evidence: actual OpenSSH configuration-inheritance and explicit-override tests, nil-port and legacy decode checks, helper isolation tests, and focused editor/import checks. Review specification then quality before proceeding.

## Task 3: Build and real integration evidence

Update affected SSH architecture/setup documents to describe normal configuration inheritance and explicit profile overrides. Build IbudoDebug and create both authorized profiles using only a display name and alias, with no copied credentials or proxy settings. Verify passwordless terminal login, helper/shell installation, trusted cwd, Files, and reconnect. Collect trace and Activity evidence. Earlier snapshot-loading evidence is superseded and cannot establish acceptance of this corrected flow. Fix only demonstrated regressions in scope through a subagent and review those fixes.

Final gates: targeted tests above; appropriate Xcode integration checks; successful debug build; `git diff --check`; full repository file-length lint; runtime evidence for each acceptance criterion. Report any unverified behavior explicitly. No feature commit, push, or PR unless separately requested.
