# Native snippets checkpoint

2026-11-12, current feat/server-panel-services working tree. No commit.

Implemented native production server snapshots and asynchronous snippet actions. Production creates ServerSnippetsService in IbudoApp and passes it through RuntimeLaunchBootstrap inputs. RuntimeLaunchFoundationComposition constructs ServerSnippetsRuntime, which lists snippets, waits for revision changes, retries failed connections with a fresh list, rejects stale snapshot generations, and reports failure without local fallback. Existing local-store integration fixtures now explicitly inject localSnippetStore.

ServerSnippetsRuntime fetches canonical content before copy/edit/paste, preserves the captured action context and verifies owner identity after suspension. Native effects still handle composer drafts, terminal paste and clipboard. Editor delivery checks the original workspace/tab remains selected; terminal delivery requires the original pane still exists. SnippetActionRuntimeComposition owns this cohesive wiring, extracted from the shared action composition.

Mutations prevent simultaneous submission. Unknown outcomes retain ServerSnippetOperation and the original request. Retry reads that receipt rather than replays the mutation; successful recovery closes the original draft, while changed requests require a fresh submission after recovery. Injected services without receipt support fail closed. No local store access in the production mutation/read paths.

AppShell and MainWindow expose an optional asynchronous snippets dispatch callback. Existing sync fixtures keep their original path. Production panel actions return a recognized pending placeholder while the callback owns real completion. Save keeps its draft until success; panel controls and editor dismissal are disabled while work is pending. Delete confirmation survives submission. Async edit does not reopen the cached model row.

Files added:
- Ibudo/RuntimeComposition/ServerSnippetsRuntime.swift
- Ibudo/RuntimeComposition/SnippetActionRuntimeComposition.swift
- IbudoTests/ServerSnippetsRuntimeTests.swift

Files changed for snippets:
- IbudoCommands/Snippets/SnippetActionHandlers.swift
- IbudoCommands/BuiltInSnippetActionDescriptors.swift
- Ibudo/RuntimeComposition/RuntimeLaunchFoundationComposition.swift
- Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Actions.swift
- Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift
- Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift
- Ibudo/RuntimeLaunchBootstrap.swift
- Ibudo/Runtime/IbudoRuntime.swift
- Ibudo/IbudoApp.swift
- IbudoAppShell/Snippets/SnippetsPanelModels.swift
- IbudoAppShell/Snippets/SnippetsPanelView.swift
- IbudoAppShell/AppChrome/AppShellView.swift
- IbudoAppShell/Windowing/MainWindowView.swift
- IbudoTests/RuntimeLaunchBootstrapSnippetsTests.swift

Verification performed by worker: swift-format over touched Swift with .build/ssh-swift-format.json, and git diff --check, both successful. No builds, tests, GUI, process changes or commits performed. Root owns all verification.

Root follow-up:
- Add ServerSnippetsRuntimeTests.swift to hosted integration target and exclude from the unit target, following RuntimeLaunchBootstrapSnippetsTests.swift; regenerate project.
- Run coordinated compile, required repository file_length lint, and focused selectors IbudoIntegrationTests/RuntimeLaunchBootstrapSnippetsTests and IbudoIntegrationTests/ServerSnippetsRuntimeTests.
- New tests cover revision refresh, delayed canonical read with original paste target, failed Save draft retention, original receipt recovery/no replay, and pending UI draft retention. These tests are written but unrun.
- Runtime/GUI acceptance remains root/user-owned, including local terminal/composer/managed SSH insertion, reopen persistence, and concurrent client changes.
