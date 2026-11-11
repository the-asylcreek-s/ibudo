# Image replay and session reset fixes

Implemented against `feat/terminal-server-prototype`.

Image snapshots now upload stored RGB/RGBA pixels and decoded PNGs, restore ordinary and Unicode-placeholder placements, and retain pending direct image chunks. Placements are emitted alongside their text rows, preserving their position in scrollback. Replay is quiet and does not move the application cursor. The image reproduction also exposed an alternate-screen replay offset; replay now homes the alternate cursor before reconstructing its cells.

Reset Session Restore follows the requested behavior. Open terminals keep running. Reset atomically records their saved local IDs while clearing layout rows. On next launch, before terminal runtime construction, the app terminates recorded sessions that have not been saved again. Acknowledged cleanup clears the record; errors retain it for retry. Managed SSH sessions retain their existing lifecycle.

## Verification

- The original image regression failed before the serializer change. Pixel/placement roundtrips now pass for RGB, PNG transparency, scrollback, primary/alternate screens, wrapped rows, deletion, chunked replay, and reconnect during an unfinished upload.
- Full Go race suite and `go vet` passed. [Race log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/image-reset-go-tests.log)
- Focused SwiftPM checks passed: 30 storage/migration tests across six suites and 29 command-catalog tests. [Log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/reset-swift-tests.log)
- All 43 session-persistence coordinator component tests passed. The fixture now includes the new cleanup migration. [Log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/image-reset-component-tests.log)
- Native acceptance used the actual `IbudoDebug` target with temporary storage namespace `IbudoFixAcceptance`. The red image stayed visible in the same position after quit/relaunch, and Python PID 64483 survived. [Before](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/image-reset-acceptance/image-before-small.jpg), [after](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/image-reset-acceptance/image-after-small.jpg).
- Native startup cleanup used a seeded disposable database representing reset followed by saving one of two tabs. Before relaunch both shells and the running image job were alive. Relaunch removed unsaved shell 63936 and job 64483, preserved saved shell PID 65913, and acknowledged the cleanup record. This verifies the real startup/helper path; coordinator tests separately cover action dispatch, confirmation and autosave suppression. [Result](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/image-reset-acceptance/after-reset.json)
- Debug builds and required SwiftLint `file_length` check passed. No error-level file-length findings. [Build](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/image-reset-final-build.log), [lint](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/image-reset-file-length.log).

The disposable helper, sessions and storage were removed. The original Debug helper PID 58961, shell PID 58963, and production app PID 83970 were preserved. The normal Debug storage namespace was restored in the final build.

## Scope

This fixes the demonstrated static-image replay failure. Relative placements, animation playback, and file/shared-memory image transports are not established as replay-compatible. The server retains its existing direct-only transport policy. Reset cleanup covers local session IDs recorded by reset; it does not indiscriminately terminate every process absent from the current layout.

The rebuilt helper must be adopted before the normal Debug app gains the image fix. Its existing old helper was intentionally not restarted because doing so would end the preserved shell. Restart Server on the update prompt applies the new helper when that session can end. The production app was not installed or replaced.
