# Snippets server implementation notes

Read-only Sol repository review, 2026-11-12. Implement after IBD-11 provides shared SQLite coordination.

## Preserve existing storage semantics

Schema v1 through v12: snippets(id TEXT PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL). Arbitrary string IDs, duplicate titles allowed, duplicate IDs fail without replace. Missing read/update returns nil; missing delete false. Title trims Foundation whitespacesAndNewlines; body validated nonblank but preserved exactly. Order by julianday(updated_at) DESC, title COLLATE NOCASE ASC, id ASC. Read whole/fractional ISO8601 timestamps; write millisecond precision; preserve created_at.

## Implementation

- Go typed list/get/create/update/delete reuses IBD-11 ready-bound DB lease: shared sibling lock, open existing without CREATE, schema validation, transaction, close before unlock. No storage migration or Swift server companion. Own host_snippets.go plus tests and service registration/protocol docs.
- Mutations and snapshot reads must bind content to committed revision. Existing envelope reads revision before handler; successful mutation must return committed revision. Invalidate after commit only, not validation/missing-delete failures. Preserve last-writer-wins without adding revision columns.
- Swift ServerSnippetsService uses identity/epoch-bound client and changes.wait. Initial/reconnect fresh list; stale generation suppression; offline failure without local fallback or mutation replay. Extract cohesive snippet runtime ownership if needed. Remove production direct SnippetStore reads/writes.
- Existing AsyncActionHandler, descriptor.asyncHandler and ActionDispatcher.dispatchAsync support this; no general dispatcher rewrite. Update snippet action descriptors/composition, panel async dispatch through app shell and runtime. Keep editor draft/confirmation until real completion, prevent duplicate submissions.
- Availability reads validated presentation snapshot; edit/copy/paste fetch canonical owner record. Do not let SnippetsPanelState.editSnippet reopen stale supplied data after dispatch. Capture insertion target before await and revalidate original target; never redirect to newly focused pane. Preserve body, bracketed paste, SSH/composer/clipboard behavior.

## Size contract

Existing store has no size limit; service requests64KiB and responses2MiB. Establish size fixtures before choosing protocol. Use bounded pagination and typed chunk transfer where needed, preserving existing large snippets. Do not silently truncate or strand records. No extra canonical draft store.

## Evidence

Go fixtures: IDs/titles, timestamp/order, Foundation-equivalent Unicode whitespace, exact multiline/CRLF/NUL bodies, missing records, rollback/reopen, two-client revisions, failed-mutation non-invalidation. Storage recovery coordination remains shared-layer ownership.

SwiftPM: identity/generation, reconnect, cancellation, no replay/fallback, size handling. Adapt RuntimeLaunchBootstrapSnippetsTests for injected service, preserve exact insertion and search. Delayed response/focus-target disappearance; failed Save retains draft; remote delete during edit.

Actual IbudoDebug: disposable create/edit/title+body search, insert local terminal/composer/mini SSH, quit/reopen same ID/content, remove only fixture IDs. Hosted suite selector IbudoIntegrationTests/RuntimeLaunchBootstrapSnippetsTests; required formatting, project generation and file_length.
