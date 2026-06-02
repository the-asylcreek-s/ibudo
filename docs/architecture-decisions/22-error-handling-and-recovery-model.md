# Error Handling And Recovery Model

Status: agreed.

- Ibudo optimizes error handling for developer and power-user workflows.
- Failures should be actionable where the user is working.
- Focused-surface failures render inline.
- Background and cross-surface failures may show brief toasts.
- Activity Log records meaningful failures and successful recovery events.
- Diagnostics carry deep detail, logs, traces, and exportable recovery evidence.
- Recovery should preserve user-authored data and keep terminals/workspaces usable whenever possible.

Recovery event model:

```text
RecoveryEvent
  id
  domain
  scope
  severity
  recoverability
  userMessage
  technicalDetail
  retryAction
  diagnosticRefs
  createdAt
  resolvedAt
```

Domains:

| Domain | Meaning |
| --- | --- |
| `config` | Ibudo TOML, Ghostty config integration, settings validation. |
| `keymap` | JSONC keymaps and shortcut conflicts. |
| `storage` | SQLite open, migration, corruption, cache/index rebuilds. |
| `ssh` | Interactive SSH terminal connection. |
| `remote_helper` | `ibudo-remote` probe, install, hello, RPC, reconnect. |
| `git` | Local Git commands and repository state. |
| `github` | `gh` commands and GitHub metadata. |
| `terminal` | Local shell launch, terminal surface creation, shell integration. |
| `file_tree` | Local and remote file operations and previews. |
| `system` | App-level operations, startup, restore, and platform failures. |

Scopes:

| Scope | Use |
| --- | --- |
| `app` | Whole app or startup path. |
| `workspace` | Workspace tab or project-level state. |
| `tab` | One tab. |
| `pane` | One terminal, SSH, file, browser, or editor pane. |
| `panel` | Sidebar, Git panel, settings panel, diagnostics panel. |
| `repo` | One Git repository. |
| `host` | One SSH host or remote capability session. |
| `action` | One command/action invocation. |

Recoverability:

| Value | Behavior |
| --- | --- |
| `retryable` | Show retry when user-triggered; allow bounded automatic retry only for safe reads. |
| `needs_user_action` | User must fix config, auth, permissions, conflicts, or host state. |
| `degraded` | A feature is unavailable, but the containing surface remains usable. |
| `auto_recovered` | Ibudo recovered automatically and records what happened. |
| `fatal` | The affected scope cannot continue safely. |

Severity:

| Severity | Meaning |
| --- | --- |
| `info` | Recovery or diagnostic note. |
| `warning` | Degraded or recovered condition. |
| `error` | Operation failed but affected scope remains usable or retryable. |
| `fatal` | A required scope cannot continue. |

Surfacing rules:

| Failure context | Primary surface | Secondary record |
| --- | --- | --- |
| Focused pane/panel action fails | Inline in that pane or panel | Activity Log |
| Background or cross-surface action fails | Brief toast when user attention is useful | Activity Log |
| Config/keymap failure | Settings/config editor and status warning | Activity Log and diagnostics |
| Startup recovery | Status warning after launch | Activity Log and diagnostics |
| App-level fatal failure | Blocking launch/window failure UI | Diagnostics export path when available |

Activity Log rules:

- Record meaningful failures.
- Record successful recovery events.
- Preserve jump context when available: pane, panel, repo, cwd, host, workspace, or action.
- Store concise user-readable details.
- Redact secrets and truncate large payloads.
- Do not store full terminal byte streams or full command output by default.

Diagnostics rules:

- Runtime logs and traces are separate from Activity Log.
- `RecoveryEvent` should carry `traceId` and `spanId` when available.
- Diagnostic export should include recent activity, relevant traces/logs, config summaries, DB summary, Git state, SSH/helper state, and recovery metadata.
- Deep technical details belong in diagnostics, not normal UI.
- User-visible errors may expose stderr, paths, host aliases, DB filenames, and hook output when useful.

Config and keymap recovery:

| Failure | Behavior |
| --- | --- |
| Invalid Ibudo TOML | Keep last valid live state or startup defaults, leave file untouched, surface failing path/key. |
| Invalid keymap JSONC | Keep last valid live keymap or default keymap, leave file untouched, surface failing path/key. |
| Invalid GUI save | Reject save, keep editor active, show inline validation. |
| External edit becomes valid after failure | Apply live, clear warning, record recovery. |
| Ghostty config reload failure | Keep terminal defaults usable, surface warning, record diagnostics. |

Ibudo must not auto-rewrite malformed user-authored TOML or JSONC. Repair/reset actions require explicit user action.

Storage recovery:

| Data class | Recovery rule |
| --- | --- |
| User-authored data | Preserve carefully; never drop silently. |
| Preferences and keymaps | Preserve carefully; user-authored files stay untouched on parse failure. |
| User history | Preserve when readable. |
| Session state | Resettable when corrupted. |
| Cache and derived data | Rebuildable. |
| Secrets | Keychain only; never exported by default. |

DB corruption behavior:

- If corruption affects only session/cache/derived data, startup should continue.
- Move a bad DB aside with timestamped recovery metadata when whole-DB recovery is needed.
- Create and migrate a fresh DB when the existing DB cannot be used safely.
- Launch with a default workspace/session if restore is unavailable.
- Record recovery when Activity Log is available.
- Protected user-authored data migration failure is app-level fatal unless a safe backup/recovery path exists.

Storage diagnostic actions:

| Action ID | Behavior |
| --- | --- |
| `diagnostics.copy_database_summary` | Copy schema version, row counts, DB path, migration status, and recovery state. |
| `diagnostics.open_database_folder` | Reveal Application Support database folder. |
| `diagnostics.reset_session_restore` | Clear only session restore tables after confirmation. |
| `diagnostics.clear_caches` | Clear rebuildable caches after confirmation. |
| `diagnostics.rebuild_indexes` | Rebuild file/search indexes. |

SSH and helper recovery:

| Layer | Failure scope | Behavior |
| --- | --- | --- |
| SSH terminal | Pane | Pane fails before usable connection; show retry. |
| Remote helper | Host/pane capability | SSH pane stays usable; remote features degrade. |
| Remote file tree/action | Panel/action | Show explicit unavailable reason when helper is absent. |

Remote helper states:

| State | Meaning |
| --- | --- |
| `checking` | Inspecting remote platform, HOME, existing helper, or capabilities. |
| `installing` | Uploading helper. |
| `updating` | Replacing helper with a compatible version. |
| `initializing` | Starting helper and waiting for hello/capabilities. |
| `ready` | Helper is available. |
| `degraded` | SSH is usable, helper-backed features are unavailable. |
| `unsupported` | Remote host cannot support the helper. |
| `failed` | Helper setup or RPC failed. |

Helper reconnect should be automatic with bounded backoff and a manual Retry action. Retries must not spam invisible prompts, auth agents, or logs.

Git recovery:

| Operation kind | Retry policy |
| --- | --- |
| Mutations: commit, pull, push, stash, patch apply, discard | No automatic retry. |
| Reads: status, branch metadata, checks, remote status | Bounded automatic retry/backoff is allowed. |

Git failures:

- Scope to repo and action.
- Serialize mutations per repo.
- Coalesce and cancel read refreshes when useful.
- Surface mutation failures inline with stderr and hook output.
- Keep previous successful read snapshot visible when a refresh fails.
- Show lock/auth/conflict states as actionable inline errors.
- Record every Git and `gh` operation success/failure in Activity Log.

Testing:

| Area | Coverage |
| --- | --- |
| Event model | Each domain maps to a typed `RecoveryEvent`. |
| Surface routing | Focused failures inline; background failures toast when useful. |
| Activity Log | Failures and recovery events persist with context. |
| Config recovery | Invalid TOML/JSONC keeps last valid live state and does not rewrite files. |
| DB recovery | Session/cache corruption does not block startup; protected data failure escalates. |
| SSH helper | Helper failure degrades remote features without breaking SSH terminal. |
| Git retry policy | Mutations are not auto-retried; read refresh failures keep stale data and error state. |
| Diagnostics | Export includes recovery events, trace IDs, DB/config summaries, Git state, and SSH/helper state. |
| Redaction | Secrets and large payloads are redacted/truncated. |

Reference lessons:

- Zed's remote stack treats SSH as managed transport and makes reconnect state explicit.
- Zed's remote platform parser tolerates shell-init noise before `uname` output.
- Warp keeps failed settings reloads scoped to failed keys and prevents overwriting broken user config.
- Warp separates interactive SSH usability from enhanced remote-server capability and falls back on helper failure.
- Muxy and cmux keep settings user-editable, reloadable, and backed up before mutation.
- cmux validates settings edits and keeps rollback paths for user-owned config.
- T3 Code uses typed Git/VCS errors, keeps stale successful source-control data on refresh failure, and separates transport retry from application failure.
- T3 Code's local trace files and `traceId`/`spanId` diagnostics show how user-visible failures can connect to deeper evidence.
