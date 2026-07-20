# Ibudo SSH 10 Design

Date: 2026-07-19
Task: `ssh.10: SSH Profile Login And Key-Passphrase Insertion`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The catalog, completion tracker, ADRs 34 through 36, completed SSH profile and
credential work, current action/focus/runtime seams, OpenSSH behavior, and focused
reference research settle the boundary.

The product goal is explicit use of a saved SSH credential without pretending that
Ibudo understands the terminal prompt. The user chooses either **Insert SSH Login
Password** or **Insert SSH Key Passphrase** for the focused live profile-backed SSH
pane. Keychain authorizes release, Ibudo revalidates the target, and the terminal
runtime inserts only the secret bytes. Ibudo never sends Enter, identifies the prompt,
or claims that OpenSSH consumed or accepted the secret.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ssh.05` through `ssh.11`,
  `terminal.04`, and `command-system.03`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed-task routing.
- ADR 34 for OpenSSH protocol and prompt ownership.
- ADR 35 for fixed-policy Keychain credentials and profile-purpose links.
- ADR 36 for user-initiated secret insertion.
- The accepted `ssh.07`, `ssh.08`, and `ssh.09` designs, plans, completion evidence,
  and current implementations.
- `ActionRegistry`, `ActionContextSnapshot`, command-palette dispatch and focus
  restoration, configurable keymaps, and action diagnostics.
- `SSHPaneLaunchIdentity`, `SSHProcessLifecycleSnapshot`, `SSHCredentialStore`,
  `SSHCredentialKeychainStore`, and their tests.
- `TerminalRuntimeRegistry`, the Ghostty in-memory SSH terminal path, the host-managed
  PTY session, input delivery, and runtime tests.
- Current OpenSSH source and manuals for interactive password, keyboard-interactive,
  askpass, prompt repetition, and terminal ownership.
- Focused comparison with Zed, Warp, Ghostty, Muxy, Macterm, cmux, and t3code.

## Decision

Add two payload-free, locally invoked actions:

```text
ssh_profile.insert_login_password
ssh_profile.insert_key_passphrase
```

Each action derives its target and purpose from the current focused SSH pane and the
closed action identity. It does not accept a pane ID, profile ID, credential ID,
purpose, or secret in `ActionRequest`.

Execution is deliberately blind:

1. Capture and validate the focused profile-backed pane, process generation, exact
   purpose link, and credential metadata.
2. Retrieve that exact credential from Keychain off the main thread.
3. Revalidate every target and purpose condition after Keychain returns.
4. Deliver the secret through a dedicated terminal-runtime operation bound to the
   same pane and process generation.
5. Release app-owned plaintext references after delivery succeeds or fails.

The action sends no submission byte. The user remains responsible for invoking the
right action at the right time and pressing Enter when ready.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Explicit blind insertion through one revalidated PTY generation | Selected | Matches ADR 36 and gives the user useful saved-credential access without changing OpenSSH ownership. |
| Forced `SSH_ASKPASS` helper or credential broker | Rejected | It changes launch and authentication interaction, brokers OpenSSH prompts, and supersedes the accepted architecture. |
| Terminal-output or prompt-text detection | Rejected | Prompt wording is unstructured, localized, and shared by password, passphrase, keyboard-interactive, MFA, and unrelated programs. |
| Termios or echo-state gating | Rejected | Echo-off is a heuristic, can describe unrelated input, and does not identify credential purpose or the receiving program. |
| Pasteboard, composer, snippets, or general paste delivery | Rejected | These expose the secret to generic text state and cannot enforce the required pane-generation boundary. |
| Automatic delivery during launch or automatic Enter | Rejected | It removes user ownership of timing and submission and could send a secret to the wrong interaction. |

## Scope

Included:

- Register the two catalog action IDs with stable user-facing titles.
- Make them discoverable through the existing command-palette action source when
  available and bindable through the existing user keymap.
- Derive eligibility from the focused live `.profile(...)` pane, current OpenSSH
  generation, profile-purpose link, credential metadata, and direct-delivery support.
- Retrieve one exact Keychain item only after explicit action execution.
- Revalidate pane, profile, generation, keyboard ownership, purpose link, and runtime
  before delivery.
- Add one secret-specific terminal-runtime path that bypasses all general text/paste
  facilities.
- Prevent concurrent insertions from reordering bytes for one pane generation.
- Preserve bounded user outcomes and privacy-safe diagnostics.
- Prove command, focus, Keychain, runtime, PTY, privacy, and user-interaction behavior.
- Leave a reusable infrastructure seam for `ssh.11` without registering or exposing
  the administrator-password action in this task.

Excluded:

- Prompt detection, screen scraping, terminal-output parsing, shell integration, or
  authentication-method inference.
- Askpass helpers, sockets, brokers, environment variables, or automatic credential
  delivery.
- Automatic Enter, carriage return, newline, retry, repeat, reconnect, or launch-time
  insertion.
- Insertion into `.manual(...)` SSH panes or plain `ssh` commands inside local
  terminals.
- Administrator-password insertion, `sudo` or `su` recognition, or remote privilege
  claims owned by `ssh.11`.
- New profile fields, credential editing, credential sharing, policy selection, or
  Keychain migration.
- A default keyboard shortcut, new keybinding editor, or new command-palette layout.
- A global credential manager, credential picker, or secret reveal/copy UI.
- Local-control, automation, URL, restoration, replay, or other non-local-user
  invocation.
- Authentication success, remote readiness, prompt-consumption, or password-correctness
  status.
- A new general-purpose raw terminal input API.

## Completed-Task Routing

| Completed task | `ssh.10` use |
| --- | --- |
| `command-system.03` | Use registry-backed payload-free actions, captured palette context, async dispatch, availability, and normal action search. |
| `terminal.04` | Preserve existing keyboard and terminal focus ownership while adding a separate secret path rather than changing paste behavior. |
| `ssh.05` | Apply ADRs 34 through 36 without reopening askpass, prompt detection, or protocol ownership. |
| `ssh.07` | Resolve the current valid profile and purpose link through the existing profile runtime/store; do not add a second profile surface. |
| `ssh.08` | Reuse fixed-policy exact-item Keychain retrieval and SQLite metadata/purpose links without loading secrets during availability. |
| `ssh.09` | Reuse `.profile(...)` launch identity, isolated typed argv, immutable launch snapshot, and generation-backed local process state. |
| `activity-diagnostics.02` | Use bounded allowlisted insertion outcomes while excluding generic pane, profile, credential, terminal, and Keychain detail. |

`ssh.10` does not replace any of these owners. It connects them at the explicit action
boundary and unblocks only `ssh.11`.

## Action Registration And Discovery

Register these descriptors:

| Action ID | Title | Category | Context |
| --- | --- | --- | --- |
| `ssh_profile.insert_login_password` | Insert SSH Login Password | SSH | SSH pane |
| `ssh_profile.insert_key_passphrase` | Insert SSH Key Passphrase | SSH | SSH pane |

Both actions:

- use an empty payload schema;
- require no dispatcher confirmation because the explicit action plus Keychain's saved
  user-presence policy are the authorization path;
- are classified as terminal-external-state mutations;
- are excluded from generic Activity Event recording;
- are not allowlisted for Local Control or any remote invocation path;
- appear only when their matching credential purpose is configured and every other
  availability gate passes;
- remain valid user-keymap targets without receiving default shortcuts in `ssh.10`.

There is no separate `Insert Credential` action and no runtime purpose picker. The two
names express distinct user intent even if profile configuration or terminal text
would suggest another authentication method.

The command palette uses the context captured before its search field takes platform
focus. Selecting either action closes the palette and restores the captured terminal
keyboard owner before Keychain retrieval begins. Direct keymap invocation already
requires the SSH pane to own keyboard input. Modal, settings, composer, panel text
input, and native text input ownership make the actions unavailable.

## Availability Contract

Availability is advisory and side-effect free. It performs no Keychain or
LocalAuthentication call.

An action is available only when all conditions hold:

- The current keyboard owner is an SSH pane, not merely the selected pane, delivery
  fallback, or last terminal-like pane.
- The pane still exists and its terminal surface can accept secret delivery.
- Its launch identity is `.profile(...)`, not `.manual(...)`.
- Its SSH lifecycle snapshot is `running` for one current process generation.
- The profile ID from the launch identity resolves to one current valid stored profile.
- That profile has exactly one link for the action's closed purpose.
- The linked credential metadata exists and is valid.
- No insertion operation is already in flight for the same pane generation.

The Login action requires the `login_password` link. The Key-passphrase action requires
the `private_key_passphrase` link. They are evaluated independently, so configuring
only one purpose exposes only its matching action. Authentication mode, identity-file
count, rendered prompt, terminal history, echo state, and OpenSSH configuration do not
add or remove availability.

Unavailable reasons are bounded and do not contain pane, profile, credential, host,
username, identity-path, or Keychain details. A missing link is presented as the
action not being configured for the focused profile. A missing or invalid profile is
presented as the profile being unavailable, not as a Keychain claim.

## Insertion Target

Use an in-memory, non-Codable target value:

```text
SSHSecretInsertionTarget
  paneContentID
  profileID
  processGeneration
  purpose
  credentialID
```

The value is internal execution state. It is never placed in an `ActionRequest`,
restoration payload, activity record, trace field, crash annotation, accessibility
value, or persistent store.

The target deliberately excludes host, username, profile title, identity path, prompt
text, and terminal content. It also does not require the current stored profile
revision to equal the pane's launch revision. An unrelated profile edit must not make
the action unusable for an already running pane. Revalidation instead requires:

- the same existing pane and `.profile(...)` profile ID;
- the same running process generation;
- the same current purpose-to-credential link; and
- valid current credential metadata.

If that purpose link is changed or deleted at final revalidation, the pending
operation fails even if the old Keychain item remains.

## Execution And Revalidation

Execution follows this sequence:

1. Re-run availability against authoritative current state on the main actor.
2. Capture `SSHSecretInsertionTarget` and claim one in-flight slot for its pane and
   generation.
3. Retrieve `credentialID` through `SSHCredentialKeychainStore.retrieve(id:)` on the
   existing user-initiated security scheduler, never the main actor.
4. Validate the returned data against the existing non-empty, UTF-8, 4,096-byte, and
   forbidden-control-byte credential invariant without trimming or normalization.
5. If task cancellation is observed before or after the blocking Security call,
   discard any returned data and deliver nothing.
6. Return to the main actor and wait up to one second for Ibudo to regain application
   focus after system authentication.
7. Rebuild current focus, pane, profile, lifecycle, link, and runtime state from their
   authoritative owners.
8. Require exact equality with every target field and require the app/window to remain
   eligible for local keyboard delivery.
9. Call the dedicated terminal secret-delivery operation with the secret bytes, pane
   ID, and expected process generation.
10. Discard the action's plaintext references and release the in-flight slot on every
   exit path.

The system authentication sheet may temporarily own platform focus. That sheet alone
does not invalidate the operation. After it closes, the bounded readiness wait allows
Ibudo to become active before rebuilding current state. The logical and realized
keyboard target must then be the captured SSH pane. Any current mismatch reports
`unavailable` and delivers nothing. No transition history is retained: a transient
change that restores the exact captured target before final revalidation may proceed.

Only one insertion may be in flight for one pane generation. A second invocation is
unavailable until the first finishes. Operations for different pane generations may
proceed independently because each remains exact-target revalidated. The coordinator
does not queue secrets; queuing could deliver later than the user intended.

## Keychain Outcome Mapping

The fixed `ssh.08` protection policy remains unchanged. Availability reads only
SQLite-backed metadata; execution performs one exact Keychain retrieval.

| Keychain result | Insertion result |
| --- | --- |
| Exact data returned | Continue to post-retrieval revalidation. |
| User cancelled | `cancelled` |
| Authentication failed or was denied | `authentication_denied` |
| Item missing | `credential_missing` |
| Keychain locked, interaction unavailable, or bounded generic failure | `unavailable` |

Raw `OSStatus`, Security error text, service, account, access group, query attributes,
credential identity, and returned byte count never cross the Keychain adapter boundary.

Stored credentials are already non-empty, bounded to 4,096 UTF-8 bytes, and reject
NUL, carriage return, and line feed. Retrieval rechecks that invariant before PTY
delivery so malformed or unexpected Keychain data cannot introduce a submission or
unbounded write. Failure is bounded as `unavailable`; the check never logs the value,
length, invalid bytes, or rejection reason. It does not normalize or trim the secret.

## Dedicated Terminal Delivery

Add a secret-specific terminal-runtime capability. Its public contract accepts only:

```text
secret bytes
paneContentID
expected SSH process generation
```

It returns a bounded result equivalent to:

```text
delivered
unavailable
failed_before_delivery
failed_may_be_partial
```

The runtime revalidates that:

- the registry entry is a live running SSH terminal;
- the current SSH lifecycle generation matches the expected generation;
- the adapter supports secret delivery;
- the adapter handle and host-managed SSH session belong to the same generation; and
- the session is still open when the write begins.

The operation writes directly to the host-managed SSH PTY input. It does not call the
Ghostty clipboard binding, `TerminalRuntimeRegistry.pasteText`, composer, snippets,
`input.send_key`, a general raw-input endpoint, or the system pasteboard.

The low-level writer completes ordinary interrupted or partial system writes as part
of the same one-shot request. If it fails before any byte can have reached the PTY, it
returns `failed_before_delivery`. If failure occurs after any byte may have reached the
PTY, it returns `failed_may_be_partial`. No result exposes an offset, byte count,
secret length, or remaining suffix.

Both failure forms map to the public `delivery_failed` outcome. Neither retries
automatically, queues a suffix, or offers one-click retry. The possible-partial form
uses stronger user copy instructing the user to inspect or clear the terminal input
before deliberately invoking the action again.

`delivered` means the runtime completed the one-shot write for the intended pane
generation. It does not mean OpenSSH read the bytes, the active terminal reader was
OpenSSH, echo was disabled, a password was correct, authentication succeeded, or a
remote shell started.

## Submission And Terminal Ownership

Secret delivery contains exactly the stored bytes. It appends no:

- newline;
- carriage return;
- Enter key event;
- bracketed-paste marker;
- escape sequence; or
- prompt-dependent prefix or suffix.

The action never reads rendered text, scrollback, terminal cells, accessibility text,
PTY output, shell-integration state, termios flags, or keyboard echo state before or
after delivery.

OpenSSH may ask repeatedly, choose another authentication method, run
keyboard-interactive or MFA prompts, or pass terminal control to a remote program.
Ibudo does not classify those states. Every additional insertion requires another
explicit local user action.

## Outcomes And User Feedback

The bounded action outcomes remain:

```text
inserted
unavailable
cancelled
authentication_denied
credential_missing
delivery_failed
```

The normal invocation surface presents bounded feedback. Copy uses these meanings:

| Outcome | Meaning and user guidance |
| --- | --- |
| `inserted` | The runtime accepted the bytes without submitting them. The user still presses Enter when ready. |
| `unavailable` | The action cannot safely run in the current context. No Keychain or authentication claim is made unless retrieval was attempted. |
| `cancelled` | The user cancelled system authentication or the action. Nothing was delivered. |
| `authentication_denied` | System authentication was denied. Nothing was delivered. |
| `credential_missing` | The saved local credential is missing. The user replaces it through the existing profile editor. |
| `delivery_failed` | Delivery did not complete. If partial delivery is possible, the user is told to inspect or clear terminal input before trying again. |

No outcome claims prompt recognition, credential correctness, secret consumption,
OpenSSH authentication, remote connection, shell readiness, or elevated privilege.

The task adds no persistent success history and no secret-specific global management
surface. Palette failure keeps or restores the existing bounded feedback behavior.
Keymap invocation uses the same bounded action result and accessibility announcement
path; it does not open the SSH sidebar or profile editor automatically.

## Diagnostics And Privacy

The two action requests are payload-free. Secrets and secret-derived values are absent
from:

- SQLite, WAL, shared-memory files, `UserDefaults`, restoration, caches, and temporary
  files;
- argv, environment values, command text, action payloads, palette state, keymaps, and
  Local Control;
- pasteboard, composer, snippets, generic terminal paste/input, accessibility values,
  screenshots, previews, and exports;
- logs, runtime traces, Activity Events, lifecycle warnings, OSLog, crash annotations,
  crash metadata, and diagnostic exports.

Insertion diagnostics use a dedicated allowlist containing only:

```text
operation family
bounded outcome
duration bucket
delivery may be partial: true/false, only for delivery_failed
```

They exclude pane, window, workspace, tab, profile, credential, host, username,
identity path, purpose-link identity, Keychain query, terminal content, terminal bytes,
secret length, byte counts, focus titles, cwd, repo path, raw errors, and correlation
fields that reveal those values.

The generic `action.dispatch` and Activity Event paths currently project context IDs,
titles, and paths. These two actions must use a privacy-filtered dispatch projection
and must not append generic failure/unavailable Activity Events. Dedicated diagnostics
own their complete observable record.

Plaintext lifetime is minimized without claiming guaranteed Swift, allocator, kernel,
PTY, or OpenSSH zeroization. App-owned references are released on every outcome and
are never retained for retry.

## Failure And Recovery

| Condition | Required behavior |
| --- | --- |
| No focused SSH pane, `.manual(...)`, local terminal, missing link, invalid metadata, non-running process, or unsupported runtime | `unavailable`; no Keychain call. |
| Palette closes but captured terminal focus cannot be restored | `unavailable`; no Keychain call. |
| Keychain cancellation or denial | Bounded outcome; no delivery. |
| Keychain item missing | `credential_missing`; replacement stays in the existing profile editor. |
| App readiness times out, or focus, app/window ownership, pane, profile ID, generation, or purpose link differs at final revalidation | `unavailable`; discard returned data. |
| Process exits after revalidation but before adapter write | `delivery_failed` or `unavailable`; no retry. |
| Write may be partial | `delivery_failed` with stronger inspection/clear guidance; no retry or suffix delivery. |
| Diagnostic recording fails | Do not change the insertion outcome and never fall back to detailed generic error logging. |

Cancellation is not denial. Denial is not a missing item. A missing item is not profile
corruption. A live OpenSSH process is not proof of a waiting credential prompt.

Profile editing remains the recovery surface for missing credentials. Reconnect,
terminal clearing, input cancellation, or another deliberate insertion remain user
decisions; `ssh.10` adds no automated recovery workflow.

## Runtime And Ownership Boundaries

| Owner | Responsibility |
| --- | --- |
| `IbudoCommands` | Payload-free descriptors, purpose-bound handlers, availability/result mapping, and no default shortcut. |
| `IbudoStorage` | Current valid profile and exact purpose-link metadata reads; no secret reads. |
| `IbudoServices` | Exact Keychain retrieval, bounded Security errors, and serialized insertion coordination. |
| `IbudoPaneRuntime` | Current pane content and `.profile(...)` launch identity. |
| `IbudoTerminalRuntime` | Current SSH generation, live state, focus evidence, secret-specific delivery, and possible-partial classification. |
| `IbudoApp` runtime composition | Wire profile reads, Keychain retrieval, focus revalidation, terminal delivery, and privacy-filtered diagnostics. |
| `IbudoAppShell` | Existing command-palette discovery/feedback, focus restoration, and bounded accessibility feedback. |
| OpenSSH | Prompting, authentication negotiation, terminal interaction, repeated prompts, consumption, and protocol outcome. |
| macOS Keychain | Fixed-policy release authorization and system authentication UI. |
| User | Action choice, timing, terminal inspection, submission, and recovery after uncertain delivery. |

The host-managed SSH launch identity must remain available to the authoritative
revalidation path. A terminal registry boolean such as `isSSH` is insufficient because
it cannot distinguish `.manual(...)` from `.profile(...)`. Retain or resolve the typed
launch identity without copying credential links or secrets into the immutable launch
snapshot.

## Tests And Verification Evidence

### Core And Commands

- Both action IDs are registered once with exact titles, empty payload schemas, SSH
  context, no confirmation, no default keybindings, and no Local Control allowlisting.
- Each action appears only when its matching purpose is configured and all availability
  gates pass.
- Availability accepts only the current keyboard-owned live `.profile(...)` SSH pane
  with the matching link and metadata.
- `.manual(...)`, local terminals running `ssh`, selected-but-not-keyboard-owned panes,
  stale palette context, missing links, invalid metadata, non-running generations, and
  in-flight targets are unavailable.
- Login and Key-passphrase actions select only their closed purposes and never accept a
  runtime purpose payload.
- Availability fakes prove zero Keychain calls.

### Coordinator And Keychain

- Exact credential UUID retrieval occurs once per execution and off the main actor.
- Cancellation, denial, lock/unavailability, missing item, and generic failure map to
  the bounded outcomes without raw error leakage.
- Post-retrieval tests cover focus, app/window, pane replacement, pane close, profile
  deletion, profile-ID change, generation change, process exit, link replacement, link
  removal, metadata invalidation, and runtime loss.
- Unrelated profile edits with the same profile ID and exact purpose link remain valid.
- Two concurrent actions for one pane generation cannot reorder or queue secret bytes.
- Retrieved data is not retained after success, failure, cancellation, or revalidation mismatch.

### Terminal Runtime

- Dedicated capability tests reject non-SSH, non-running, wrong-generation, missing-
  session, closed-session, and unsupported-adapter targets.
- A real host-managed PTY test proves exact secret bytes reach the child without CR,
  LF, Enter, bracketed-paste markers, or pasteboard mutation.
- Writer tests cover interrupted writes, ordinary partial writes within one request,
  failure before delivery, and failure after possible partial delivery.
- Neither failure automatically retries, resends a suffix, exposes byte counts, nor
  retains the secret.
- Adapter and registry race tests prove an old generation cannot receive bytes after
  reconnect or replacement.

### App Composition And Privacy

- Command-palette selection restores the captured SSH keyboard target before Keychain
  retrieval and revalidates it afterward.
- Keymap dispatch uses the same coordinator and does not bypass focus or generation
  checks.
- Debug composition tests prove production profile, credential, focus, and terminal
  dependencies are installed.
- Privacy sentinels prove the secret, its length, credential/profile IDs, host,
  username, pane details, and raw Keychain errors do not enter action payloads, traces,
  Activity Events, restoration, pasteboard, accessibility, argv, environment, files,
  or crash metadata.
- Generic action tracing and Activity Event recording are suppressed or privacy-
  projected for these two action IDs; dedicated insertion diagnostics contain only the
  allowlist.

### Live And Signed-Host Evidence

- Signed `IbudoDebug.app` retrieves a protected test credential only after real system
  authentication and delivers it to the exact live profile-backed test pane.
- Cancelling or denying the Keychain sheet delivers nothing.
- Switching focus, tabs, windows, or generations while authentication is pending
  delivers nothing.
- The terminal receives no Enter and remains awaiting user submission.
- No prompt detection, output parsing, askpass helper, pasteboard mutation, or secret-
  bearing environment value appears in runtime evidence.

Automated tests may observe controlled fixture output to prove delivery mechanics.
Production code must not observe terminal output to authorize, select, or classify a
credential.

## UI Verification Ownership

Automated AppShell and Computer Use evidence owns:

- exact palette titles and eligible/ineligible visibility;
- no default shortcut plus user-keymap discoverability;
- focus restoration around palette invocation;
- bounded fake-Keychain outcome copy;
- no secret in accessibility values or screenshots; and
- focus, modal, and profile-state failure presentation.

The user owns final interactive acceptance for:

- real Touch ID or Mac-password Keychain release;
- perceived safety of action naming and command-palette discovery;
- configured keybinding use, if desired;
- exact no-Enter behavior in a real OpenSSH password and key-passphrase interaction;
- focus changes while system authentication is pending;
- possible-partial-delivery warning and manual recovery clarity; and
- VoiceOver announcement timing and usefulness.

Computer Use does not substitute for Keychain user-presence prompts or final terminal
interaction judgment. Completion documentation and tracker status must wait for this
explicit user-owned signoff.

## Exit Criteria

`ssh.10` is complete only when:

- `ssh_profile.insert_login_password` and
  `ssh_profile.insert_key_passphrase` are registered payload-free actions;
- each action appears only when its matching saved purpose is configured and every
  availability gate passes;
- each is available only for a keyboard-focused live `.profile(...)` SSH pane with one
  exact current purpose link and valid credential metadata;
- availability performs no Keychain operation;
- execution retrieves one exact item and revalidates pane, profile, generation, focus,
  and purpose afterward;
- one in-flight operation per pane generation prevents reordered or queued delivery;
- delivery uses the dedicated secret path and never pasteboard, composer, snippets,
  general paste/input, action payloads, argv, or environment values;
- delivery sends no Enter, CR, LF, bracketed-paste marker, or other submission data;
- production code never observes terminal output or echo state;
- possible partial delivery is never retried automatically and is reported with
  bounded recovery guidance;
- `.manual(...)` panes and plain `ssh` inside local terminals remain ineligible;
- diagnostics and persistence satisfy the explicit privacy allowlist;
- automated, real-PTY, signed-host, privacy, accessibility, and runtime evidence pass;
  and
- the user accepts the final Keychain, action, focus, no-Enter, recovery, and VoiceOver
  interaction.

## Risks Resolved By This Spec

- A secret cannot be selected from untrusted terminal text.
- A long-running Keychain prompt cannot deliver to a replacement pane or reconnect.
- Generic paste and action infrastructure cannot retain or expose the secret.
- Concurrent retrieval cannot reorder secret delivery for one generation.
- Partial delivery cannot trigger automatic duplication.
- `inserted` cannot become an authentication or remote-readiness claim.
- Registering the actions does not expose them to Local Control or remote automation.
- `ssh.11` can reuse the focus, target, Keychain, and delivery safeguards without
  merging administrator intent into SSH authentication.

## Remaining Risks

- The user can invoke the wrong explicit action or invoke it when an unrelated terminal
  reader owns the PTY. This is inherent in the accepted blind-insertion boundary.
- App-owned plaintext lifetime can be minimized but not guaranteed to be physically
  zeroized across Swift, allocator, kernel, PTY, and OpenSSH buffers.
- A system write can fail after possible partial delivery; the only safe recovery is
  explicit user inspection, clearing/cancellation, and deliberate reinvocation.
- OpenSSH, keyboard-interactive, MFA, remote shells, and other programs may ask for
  repeated or different input. Ibudo remains intentionally unable to classify them.
- Final safety, action naming, focus behavior, Keychain interaction, and recovery copy
  require user-owned live acceptance.

## References

- ADR 34: OpenSSH Owns Interactive SSH Protocol Behavior
- ADR 35: Keychain-Backed SSH Profile Credentials
- ADR 36: User-Initiated SSH Profile Secret Insertion
- <https://man.openbsd.org/ssh>
- <https://man.openbsd.org/ssh_config>
- <https://github.com/openssh/openssh-portable/blob/master/sshconnect2.c>
- <https://github.com/openssh/openssh-portable/blob/master/readpass.c>
- [Apple SecItemCopyMatching](https://developer.apple.com/documentation/security/secitemcopymatching)
- <https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/userpresence>
