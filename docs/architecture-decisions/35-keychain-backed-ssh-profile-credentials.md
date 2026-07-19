# Keychain-Backed SSH Profile Credentials

Status: agreed.

## Decision

- macOS Keychain stores SSH login passwords, private-key passphrases, and remote
  administrator passwords as opaque reusable credentials.
- SQLite stores non-secret credential metadata and profile links, never secret values.
- Every credential uses one fixed Keychain protection construction:
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` embedded in `SecAccessControl` with
  `.userPresence`. Keychain enforces system authentication when the item is used.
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

Credentials have no separate display label or library metadata. The direct profile
fields and the purpose-bearing profile link provide all presentation context.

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
- `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` embedded in `SecAccessControl` with
  `.userPresence`
- The target's own default private access group,
  `$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)`, authorized by that target's
  entitlement

Host, address, username, profile name, purpose, and identity-file path do not form
Keychain identity or separate credential metadata. Purpose remains in the SQLite
profile link, allowing one item to serve more than one explicit action without
duplicating its secret. Profile-owned fields and purpose provide presentation. The
Keychain item adds no label, comment, description, or profile/purpose presentation
metadata, including `kSecAttrLabel`, `kSecAttrComment`, or `kSecAttrDescription`;
SQLite stores no credential label.

## Protection Policy

Every SSH credential embeds `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` in
`SecAccessControl` with `.userPresence`. The UI explains this fixed behavior as
**System authentication required when used**. It does not promise password-only
authentication because macOS may use Touch ID or the Mac login password.

When an access-control object embeds accessibility, Ibudo does not also provide a
separate accessibility attribute. Synchronizable and legacy file-Keychain ACL options
are excluded.

The Keychain item's attributes are authoritative for release. SQLite metadata and
purpose links project only **Configured** and make no claim that an item is present or
conforming. Profile, form, panel, Root Search, and startup loading make zero Keychain
calls. Exact truth is discovered only when retrieve/use, replace/restore, or delete
executes. A separate LocalAuthentication verification does not authorize release.

Exact-dictionary unit evidence proves the required construction and absence of label,
comment, description, and profile/purpose presentation attributes. Signed-host
evidence proves that the fixed protected add succeeds under the target's private
access group without using an inspection or existence query.

## Lifecycle

- Create never overwrites an existing credential identity.
- Update targets one UUID and preserves every profile link to it.
- Profile deletion never silently deletes a shared credential.
- Secret deletion is offered only when no profile link references the credential.
- A restored profile reference projects **Configured** until an exact operation
  discovers a missing local-device-only item and requests re-entry.
- Database loss never triggers heuristic reassociation by host, username, profile
  fields, or purpose.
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
- Existing secret values are never retrieved internally merely to alter protection;
  the protection policy cannot change.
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
