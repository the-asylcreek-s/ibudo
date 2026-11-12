# Activity server implementation notes

Read-only Sol review, 2026-11-12. Implement after SSH and Snippets, reusing existing activity_events without schema migration.

## Existing behavior

ActivityEventStore.append plain INSERT rejects duplicate IDs. Git/GitHub/upload/image paste reclassify existing rows, preserving ID/time/context/attention but replacing metadata. History order occurred_at DESC,id DESC; filters AND, dates inclusive. Append retention10000rows/30days. GRDB queue observation does not observe external Go writes; server changes.wait revision is memory-only. Attention is stored/projected, no Activity read/clear API or notification-badge behavior to invent.

## Ownership and transport

Go host_activity.go/store and focused tests own typed history/get and internal owner event writes; reuse shared ready-bound DB lease from SSH, open/close per operation, no migrations/recovery/cached handle. Register services/protocol. Swift typed contracts, ServerActivityService and service tests own identity-bound paged reads/cancellation. Replace production direct history observation in diagnostics runtime with server adapter.

Use reserved metadata producer_kind/producer_instance/owning_server/epoch keys, typed projection. Missing keys mean legacy, never pretend old events server-owned. Native append centrally attributes client; Go internal writers server. Preserve reserved attribution through reclassify and metadata-size fallback. No generic public arbitrary-server-event append API.

Bounded polling while Activity visible is cross-process correctness path; immediate local-write refresh or server revisions may improve latency only. Refresh requested prefix with explicit byte-bounded pages/hasMore within2MiB envelope, publish only changed snapshots, cancel on inactive sidebar, identity/generation checks. Reveal older event via get. Reconnect replaces prefix/merges by ID, updates reclassified rows, removes pruned rows rather than appending duplicates. Prefer safe human-facing projection, not raw metadata/context. No extra revision table/triggers needed now.

## Event source split

Terminal creation/actual process exit/session loss from Go process owner, once with zero/two viewers. Managed SSH helper/connection/transfer lifecycle from IBD-11 Go owner. Git accepted job start/completion from host_git_command, receipt retries/status/page/ack do not append. Snippet committed mutations from owner. Files meaningful failure/mutation outcomes only, not successful polling noise.

Native close confirmations, pane changes, selection/retargeting, dispatch rejections, clipboard conversion and diagnostics copy remain client-attributed. Git remote-sync final client-refresh failure and clipboard/transfer/insertion are distinct facts correlated by operation ID; clients must not overwrite server outcomes.

Stable event ID per accepted owner operation, update start/completion under same ID preserving order/attention. Reject conflicting duplicate IDs. Never persist argv/stdin/output/snippet bodies/env/private keys/raw stderr; bounded summaries/codes/counts/approved retained paths only. Recording failure produces bounded non-recursive health evidence.

## Verification

Swift-created database fixtures prove legacy preservation, attribution/reclassification/cap, filters/order/retention, malformed metadata, unavailable storage. Cross-process insert/update/prune refresh works without GRDB dependence or cached handles. Zero/two viewers, lost replies, receipt retries/server restart produce one event and correct final update. Swift pagination/reconnect/stale generation/reveal/cancellation/retained paths. Adapt ActivityHistorySwiftPMTests, ActivityEventStoreSwiftPMTests, diagnostics panel/owner and CommandRoutingLaunchBootstrapTests+Activity. Native Debug quit/server completion/reopen verifies headless history. Formatting, file_length and appropriate project generation required.

## Observability audit acceptance

The user explicitly requires traces and Activity for prior and ongoing server work. `docs/reports/2026-11-12-server-observability-audit.md` records current source coverage and gaps. History transport alone does not satisfy this task. Implement the owner hooks above, bounded headless structured traces and typed service-failure traces; preserve separate client facts and privacy allowlists. Reconcile started prior-epoch operations honestly without replay. Verify zero/two viewers, GUI-closed completion, duplicate receipt traffic, cross-process history refresh and redaction. Temporary upload/PR diagnostic probes must be removed before completion.
