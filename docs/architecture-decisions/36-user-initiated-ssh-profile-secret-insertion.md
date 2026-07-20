# User-Initiated SSH Profile Secret Insertion

Status: agreed.

## Decision

Ibudo registers three separate actions:

```text
ssh_profile.insert_login_password
ssh_profile.insert_key_passphrase
ssh_profile.insert_administrator_password
```

Each action retrieves the credential linked for its exact purpose and inserts only its
secret bytes into the focused live profile-backed SSH pane. The action never submits
Enter. The user decides when the terminal is requesting that credential and whether to
submit it.

This replaces automatic assistance, OpenSSH prompt interpretation, and administrator-
prompt recognition. The action name expresses the user's intention; terminal output
does not authorize or select a secret.

## Ownership

- OpenSSH owns the terminal prompt and authentication interaction under ADR 34.
- Keychain owns secret release under the saved policy in ADR 35.
- The profile owns the mapping from action purpose to credential UUID.
- Ibudo's action system owns discovery, availability, keybinding, and execution.
- The terminal runtime owns direct delivery to one revalidated pane generation.
- The user owns timing and submission.

The actions may be invoked from the command palette or through registered keybindings.
A palette need not be visible, but invocation always originates from a user action at
the device.

## Availability

An action is available only when all of these are true:

- The keyboard-focused pane is a live SSH terminal pane.
- Its typed launch identity is `.profile(...)`, not `.manual(...)`.
- The profile has exactly one credential link for the action's purpose.
- The referenced credential metadata exists.
- The current terminal runtime can accept direct secret input.

Manual-picker SSH panes remain valid SSH panes but are ineligible because they have no
Ibudo profile credential mapping. A plain `ssh` command inside a local terminal is also
ineligible.

Availability is advisory. It never retrieves the Keychain item or triggers its access
policy. Execution revalidates every security-relevant condition and discovers a
missing Keychain item at retrieval time.

## Execution

1. Capture the focused pane identity, profile identity, connection generation, keyboard
   ownership, action purpose, and exact linked credential UUID.
2. Retrieve that Keychain item. Keychain presents system authentication when required
   by the item's saved policy.
3. After retrieval, wait briefly for Ibudo to regain application focus after system
   authentication, then revalidate the same pane, profile launch identity, connection
   generation, keyboard ownership, and purpose link.
4. Deliver the secret through a terminal-runtime operation dedicated to secret input.
5. Discard the action's plaintext reference as soon as delivery completes or fails.

If authoritative state does not match at final revalidation, or readiness does not
return within the bounded wait, execution reports `unavailable` and delivers nothing.
Transient system-authentication focus changes do not invalidate an exact target that
is restored before final revalidation.

## Delivery Boundary

- Secret input never uses the macOS pasteboard.
- It never passes through composer, snippets, command text, action payloads,
  restoration, or general text-paste APIs.
- It targets exactly one captured and revalidated pane generation.
- It sends no newline, carriage return, or other submission character.
- It does not inspect terminal output before or after delivery.
- It does not claim the receiving remote process is SSH, `sudo`, `su`, or any other
  specific program.

The runtime may internally handle ordinary partial system writes while delivering one
request. If delivery fails after any bytes may have reached the PTY, Ibudo reports
failure and does not automatically retry; retrying could duplicate secret bytes.

## Action Outcomes

User-visible outcomes remain bounded:

```text
inserted
unavailable
cancelled
authentication_denied
credential_missing
delivery_failed
```

Diagnostics may record an allowlisted outcome and duration. They exclude action
payloads, secret length, credential and profile identifiers, host, username, pane
content, terminal bytes, and Keychain error descriptions that contain query data.

`inserted` means the runtime accepted delivery to the intended pane. It does not mean
the password was correct, the prompt consumed it, authentication succeeded, or remote
privilege changed.

## Consequences

- Ibudo supports stored credentials without pretending to understand OpenSSH prompts.
- Separate login and administrator actions remain clear even when both links reference
  the same Keychain item.
- Keybindings provide fast access without enabling unattended secret delivery.
- Users must invoke the correct action at the correct time and press Enter themselves.
- Automatic connection login, prompt detection, automatic submission, and manual-pane
  credential insertion are excluded.

## Supersedes

- ADR 30's automatic password and key-passphrase askpass delivery
- ADR 31's administrator-prompt recognition, short-lived prompt candidates, and
  mandatory administrator-specific user-presence rule

## References

- ADR 34: OpenSSH Owns Interactive SSH Protocol Behavior
- ADR 35: Keychain-Backed SSH Profile Credentials
