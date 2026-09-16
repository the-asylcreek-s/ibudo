# Reduce saved-profile SSH startup latency

**Goal:** Shorten warm saved-profile startup by removing a redundant SSH connection while preserving repair, authentication, cancellation, and usable-shell fallback.

**Baseline:** On September 15, mega-dev took 10.36 seconds from launching a warm saved-profile pane to its first accepted authenticated cwd report. The probe took about 3.2 seconds, a separate shell-integration installation connection about 3.1 seconds, and starting transports and obtaining cwd about 4 seconds. The prompt and Ready state were visible after startup. An integration upgrade took 19.35 seconds. These are individual live observations, not latency guarantees.

## Implementation contract

- Extend the existing probe with a read-only check of installed shell integration. Validate the reporter and generated Bash, Zsh, and session scripts, including content, ownership, permissions, and symlink protections.
- Skip the standalone best-effort integration installer only when the selected helper matches and the probe affirmatively establishes integration readiness.
- Preserve mandatory local artifact validation. Do not perform new remote writes during the probe.
- Missing, stale, damaged, or unsafe integration takes the existing repair or usable-shell fallback path. Reject malformed readiness data.
- Preserve authenticated cwd, process and capability generation boundaries, independent same-account sessions, and cancellation behavior.
- Keep the existing transport and bootstrap deadlines. Starting transport processes before a slow installer finishes can exhaust the launch-anchored handshake deadline; this change must not introduce that ordering.
- Keep cold installation, manual SSH behavior, Bash login semantics, and the status-row presentation within their current contracts.

## Ownership and checks

- Implementer owns the coordinator, shell-integration probe construction, and focused SwiftPM regressions. Split only along cohesive ownership boundaries if required by repository file_length limits.
- Root owns live before/after verification, this record, and the final build. Specification review precedes independent quality review.
- Prove fewer warm executor invocations, detection of missing/corrupt/stale integration, safe handling of symlinks and permissions, strict probe decoding, and retained best-effort failure behavior.
- Run affected SwiftPM coordinator, shell-integration, launcher, and progress suites. Run repository file_length lint, build IbudoDebug with the shared DerivedData path, and inspect the diff.
- Verify the warm path in IbudoDebug against mega-dev with before/after traces, interactive commands, authenticated cwd changes, two independent sessions, and restoration after restart. Preserve original user panes and remote shell/SSH configuration.

Work stays in the existing checkout. This implementation is not authorized for a new commit or push until requested.

## Results

- Implemented fresh integration validation in the existing probe. Verified warm saved profiles now make three setup executor calls instead of four, omitting only the standalone integration installer. The probe parsing and script construction live in the cohesive `SSHRemoteHelperProbe.swift` file.
- All 48 tests across six focused SwiftPM suites passed. Coverage includes warm reuse, manual/default preservation, legacy and malformed probe responses, incompatible helpers, failed best-effort installation, damaged and missing hooks, trailing newline and NUL corruption, owner/mode/symlink violations, active installation locks, mismatched reporters, and failed rendering. The target files are compared as bytes, without shell command substitution of their contents.
- `just generate`, `just build-debug-app`, repository file_length lint with zero errors, and `git diff --check` passed. Independent specification and quality reviews passed; quality review also ran the two new suites independently.
- Live mega-dev warm startup reached its first accepted authenticated cwd at 7.495 and 7.626 seconds, compared with the 10.356-second baseline. The observed improvement is about 27%; these small-sample timings depend on the connection. Both starts showed Ready and an interactive prompt. The probe-to-transport gap fell from approximately 3.1 seconds to milliseconds.
- Two same-account panes independently reported `/etc` and `/usr` through `cwd_source: ssh_remote`. Both saved panes restored after quitting and reopening IbudoDebug, reached Ready, and exposed authenticated cwd. Test panes were closed, the original preview selection and unfiltered profile list restored, and the updated Debug build left running.
- This optimization targets intact warm installations. Cold or damaged installations still perform verification and repair; no faster cold-start timing is claimed. Shell login semantics and first-use authentication coverage remain separate follow-up work.

Local evidence is under `.build/ssh-startup-latency/`, `.build/ssh-integration-reuse-tests-final.log`, and `.build/ssh-integration-reuse-lint.log`.
