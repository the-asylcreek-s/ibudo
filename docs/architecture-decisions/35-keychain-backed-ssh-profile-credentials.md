# Keychain-Backed SSH Profile Credentials

Status: agreed.

## Decision

- macOS Keychain stores SSH login passwords, private-key passphrases, and remote
  administrator passwords as opaque reusable credentials.
- SQLite stores non-secret credential metadata and profile links, never secret values.
- Ibudo chooses a Keychain protection policy when it saves a credential. Keychain
  enforces that policy whenever the item is retrieved.
- A credential has no intrinsic login, key-passphrase, or administrator meaning.
  Purpose belongs to the profile link that uses it.
- Different purposes may reference the same credential UUID or different UUIDs.

Keychain does not determine whether terminal text represents SSH login, a private-key
passphrase prompt, `sudo`, `su`, or another program. Ibudo names those intentions in
profile links and explicit actions; the user decides when an action is appropriate.

## Credential Model

```text
SSHCredentialReference
  id: SSHCredentialID
  displayLabel
  declaredProtectionPolicy
  createdAt
  updatedAt

SSHProfileCredentialLink
  purpose
  credentialID: SSHCredentialID
```

Purposes are:

```text
login_password
private_key_passphrase
administrator_password
```

A profile may have at most one link for each purpose. No link makes the corresponding
action unavailable. Multiple links for one purpose are invalid profile data rather
than a credential-selection prompt.

The administrator purpose describes later remote privilege escalation, not an SSH
authentication method. It may reuse the login credential when the remote system asks
for the logged-in user's password, or reference a different credential when `sudo`,
`su`, or local policy asks for another account's password.

## Keychain Item

Ibudo saves each credential as a generic-password item with:

- A versioned Ibudo SSH credential service namespace
- The credential UUID as account identity
- Secret bytes as the item value
- The data-protection Keychain
- Synchronization disabled
- Local-device-only accessibility
- Ibudo's private access group, or the app's default private group
- Optional non-sensitive display metadata

Host, address, username, profile name, purpose, and identity-file path do not form
Keychain identity. Purpose remains in the SQLite profile link, allowing one item to
serve more than one explicit action without duplicating its secret.

## Protection Policies

Ibudo initially offers two policies:

| Policy | Keychain enforcement |
| --- | --- |
| Available while Mac is unlocked | Accessible when unlocked on this device only |
| Require system authentication when used | The same local-device accessibility plus user presence |

The first policy is the default. The second lets Keychain request Touch ID or the Mac
login password during retrieval. Protection is selected per credential, not forced by
credential purpose.

When an access-control object embeds accessibility, Ibudo does not also provide a
separate accessibility attribute. Synchronizable and legacy file-Keychain ACL options
are excluded.

The Keychain item's attributes are authoritative for release. SQLite may project the
declared policy for presentation, but it cannot weaken or bypass Keychain enforcement.
Retrieval uses the Security item API; a separate LocalAuthentication verification does
not authorize release.

## Lifecycle

- Create never overwrites an existing credential identity.
- Update targets one UUID and preserves every profile link to it.
- Profile deletion never silently deletes a shared credential.
- Secret deletion is offered only when no profile link references the credential.
- Orphan inspection is explicit and never reveals secret values.
- A restored profile may reference a missing local-device-only credential and request
  re-entry.
- Database loss never triggers heuristic reassociation by host, username, or label.
- Sync, export, and private-key-content storage require separate decisions.

## Privacy And Diagnostics

- Secrets never enter SQLite, pasteboard, argv, environment values, restoration,
  exports, logs, traces, Activity Events, crash annotations, previews, or accessibility
  labels.
- Plaintext lifetime is minimized without claiming guaranteed Swift zeroization.
- Diagnostics contain only allowlisted operation outcomes and never include credential
  identifiers, profile metadata, Keychain query attributes, or secrets.

## Consequences

- Keychain, rather than Ibudo UI state, is the enforcement boundary for retrieval.
- One stored password can intentionally serve login and administrator actions.
- Separate actions do not imply duplicate Keychain items.
- Changing a credential's protection policy requires an explicit Keychain update.
- Profile editing must manage purpose-bearing links rather than untyped UUID lists.

## Supersedes

- ADR 29's untyped credential-link shape
- ADR 30's purpose-specific Keychain identity and mandatory purpose-based retrieval
  policies

## References

- <https://developer.apple.com/documentation/security/adding-a-password-to-the-keychain>
- <https://developer.apple.com/documentation/security/ksecclassgenericpassword>
- <https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility>
- <https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains>
- <https://www.sudo.ws/docs/man/sudoers.man/>
