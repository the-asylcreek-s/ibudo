# Remote preview format parity

Match the existing local classification and limits for remote text, images, and
native documents. Keep remote locations authoritative; downloaded bytes are
presentation material, not local file provenance.

## Contract

- Reuse FilePreviewPolicy with its image/native/binary/text classification order.
- Text: sniff 8 KiB, load at most 2 MiB and 20,000 lines, truncate larger files.
- Images: reuse NSImage presentation and the existing 32 MiB limit.
- Native formats: reuse QuickLook with no additional app-imposed file size cap.
- Transfer arbitrary bytes in bounded chunks. Pin a file revision across the
  transfer and validate selected/captured SSH authority for every request.
- Stream cache files to disk; cancel or reject stale work and remove partial data.
  Leases keep completed files alive through native-view lifetime, then clean up.
- Cache paths must not replace remote origin in persistence, actions, or traces.

## Ownership

Protocol worker owns helper RPC, strict Swift protocol decoding, revision and binary
transfer tests, bundled helper synchronization. Preview worker owns download/cache,
shared preview policies, rendering adapters and tests. Orchestrator owns live tests,
review, evidence, and documenting remaining differences. No follow-up commit unless
requested.

## Verification

- Raw-byte framing, strict schema, chunk bounds, revision mismatch and mutation.
- Multi-chunk text, UTF-8 boundary, local text/image limits, native formats.
- Cancellation/stale-source rejection and cache lifetime/cleanup.
- Core/registry SwiftPM, Go tests/race, focused Xcode components, helper sync/verify.
- IbudoDebug PDF and >2 MiB image render, native binary format, large-text truncation.
- Repository file-length lint and whitespace checks.

## Remaining differences to name

Remote filesystem-dependent actions, automatic watching, composer/source comments,
and Markdown filesystem resources have separate owners. Preserve their existing
restrictions unless explicitly implemented and tested here. Native documents need
download completion before QuickLook; they remain bound to the remote source.
