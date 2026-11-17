# Activity event identity and coverage

IBD-35 fixes two independent losses. The owner server generated category-only summaries and stored no target context. The history projection omitted context from client records that already contained it. In the installed database's latest 100 rows, 55 were `git.operation` with the summary `Git operation succeeded.` and no repository, host alias or pane title.

## Display contract

Activity history shows the operation, outcome and available human target. Compact context combines host, target name, terminal title and repository/directory basename. Expanded rows show full bounded target paths and names. Only explicit `display_name`, `source_name`, and `destination_name` metadata fields become display content. Arbitrary metadata, commands, terminal output, snippet bodies and credentials remain excluded. Display fields are sanitized before persistence and again on presentation. Diagnostic reports and server traces retain their separate restricted projections.

Existing records remain readable. Omitted historical context cannot be reconstructed reliably and is not invented or backfilled. New events capture target context at the owning operation, so it survives pane closure, renamed targets and owner restart.

## Event family inventory

| Family | Coverage and change |
| --- | --- |
| Terminal owner lifecycle | Created, exited, lost and failed launch. Specific lifecycle summary, directory and terminal identity; exit outcomes retained. |
| SSH connection and helper lifecycle | Accepted, connected, failed, disconnected, lost; helper ready, ended and failures. Human profile label accompanies lifecycle outcomes. |
| SSH transfers | Started and final success, failure, cancellation or unconfirmed outcome. Source and destination names retained without payloads. |
| Git owner mutations | Named command operation and repository, including conflict stage/file replacement; bounded operation verbs rather than arbitrary arguments. Read, discovery and watch traffic stays out. |
| SSH profile mutations | Added missing create/update/favorite/duplicate/delete/recover/delete-invalid and import outcomes at the server owner. Native credential-coordinated create/update bypass that server API, so the local coordinator records those mutations and credential-linked deletion, credential removal, cleanup and repair. Committed profile changes retain success with explicit warnings when credential work fails. |
| Snippet mutations | Create/update/delete now identify the snippet; failed mutations produce failure receipts. Bodies remain excluded. |
| Client Git remote workflows | Fetch/pull/push/publish operation labels and captured local repository context survive final reclassification. Existing unresolved/readback-failure semantics remain. |
| Client Git branches, stashes and hunks | Specific action labels and local repository/pane context, preserving authoritative server outcomes. |
| GitHub workflows | Action labels, local repository and pull request number where captured; lifecycle context survives reconciliation. |
| Files and file search | Listing/action failures and index rebuild/reset outcomes expose captured directory context. Existing assembly has no user file CRUD/save operation to instrument. |
| Changes renderer | Failure/recovery includes the local pane title/repository or remote host display label. |
| Upload/image/file paste client workflows | Existing lifecycle, recovery message and validated exact copy targets remain. Server transfer events provide owner-side source/destination context. |
| Terminal UI/runtime, notifications and shell integration | Existing close/exit/restore/surface/launch/shell events retain purpose-built text and existing directory context, now visible in history. |
| Configuration/keymaps/settings | Existing diagnostics and reload failures remain; configuration source path is displayed explicitly. |
| Storage/session recovery and restore | Existing recovery/reset/restore events remain; database recovery identifies original and moved paths. |
| Command dispatch, Composer, workspace reorder and app quit | Existing failure/blocked/confirmation and operation outcomes remain. App-wide operations do not invent target identity. |
| Activity diagnostics/history | Existing explicit copy/failure events remain. Routine observation and refresh do not recursively append activity. |
| Ports and browser | Ports discovery and browser/read-only navigation are not durable mutations. No success event is added for scans, polls, navigation or URL opening. Existing command-dispatch failures still apply. |

## Verification

- `just build-debug-app` passed with the final bundled server. Native checks used the rebuilt `IbudoDebug.app` and its existing Debug database. Production Ibudo was not rebuilt, installed or exercised.
- Native Git staging produced `Stage files: fixture-repo · completed`; expanded details showed the exact fixture repository path and owner source. Snippet create/delete events identified the snippet title.
- Native SSH profile creation initially reproduced a missing event despite the direct server API tests passing. The actual UI save goes through `SSHCredentialRuntimeComposition.live` and commits locally. After recording that owning path, native create and update produced separate events with the captured profile names. Favorite and deletion events also appeared. No real credentials or connections were used.
- A real Debug server restart retained terminal directory context in the new loss events. History continued to show older generic records without inventing missing information.
- Temporary profiles/snippets and the fixture terminal were removed. SQLite readback confirmed zero `IBD-35%` profiles and snippets remained. The disposable repository and isolated app copy were removed. IbudoDebug remains running with Activity visible.
- SwiftPM history/context/redaction checks passed, 18 tests. They cover every category/status combination, explicit display metadata, bounds, credential redaction, empty/legacy targets and existing retained copy paths. Log: `.build/activity-swiftpm.log`.
- Selected component suites passed, 201 tests, including Git context/branches/stashes, Git remote, GitHub persistence, native Changes activity, renderer and launch recorder. The initial run caught old assertions that prohibited now-intentional local display context; the revised assertions continue to exclude it from diagnostic traces and exclude full object IDs and subjects. Log: `.build/activity-component-tests.log`.
- Final local credential and renderer component suites passed, 25 tests, including the direct local save reproduction, partial credential failure and committed deletion with failed cleanup. Security clients are fakes. Log: `.build/activity-credential-tests.log`.
- Full terminal-server race suite passed, plus race checks against native-schema fixtures for profile exchange/create/update/replay and imports. Logs: `.build/activity-go-tests.log`, `.build/activity-go-native-tests.log`.
- Repository `swiftlint lint --no-cache --only-rule file_length` passed with warning-level findings only. `git diff --check` passed.

Automated coverage exercises event persistence, lifecycle transitions, owner attribution, redaction, replay and failure cases. Native verification sampled the workflows above; GitHub network mutations, real credential enrollment and every injected failure were not exercised interactively.
