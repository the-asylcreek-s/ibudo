# Pane Content Lifecycle

Status: agreed.

- Pane content owns runtime identity.
- Runtime handles own heavy native objects.
- SwiftUI and Bonsplit only host runtime-owned content.
- Bonsplit/SwiftUI view churn must not destroy terminal, browser, or diff-renderer runtime state.
- Closing a pane content is different from hiding it.
- Moving a pane content between pane slots must not recreate its runtime.

Lifecycle model:

```text
PaneContentRecord
  persisted identity/context

PaneContentRuntime
  live heavy objects/tasks

PaneContentLifecycleManager
  create/show/hide/focus/close/destroy

SwiftUI/Bonsplit
  layout and hosting only
```

Runtime ownership:

| Pane content type | Runtime ownership | Creation | Hidden behavior | Close behavior |
| --- | --- | --- | --- | --- |
| Terminal | `TerminalRuntimeHandle` owns Ghostty/AppKit terminal view and shell process | Lazy on first render | Keep mounted/alive, set invisible/unfocused | Confirm if needed, then tear down surface/process |
| SSH Terminal | `TerminalRuntimeHandle` owns Ghostty view and `ssh` process | Lazy on first render | Keep mounted/alive, set invisible/unfocused | Confirm/terminate SSH process, tear down surface |
| Browser | `BrowserRuntimeHandle` owns `WKWebView` | Lazy on first render | Keep alive, hide/unfocus | Stop loading if needed, release webview |
| File Preview | `FilePreviewRuntimeHandle` owns loaded preview/viewer state | Lazy | Can unload under memory pressure later | Release preview/cache |
| Changes | `ChangesRuntimeHandle` owns diff cache/tasks/watchers and the Svelte/Pierre `WKWebView` renderer | Lazy on pane open | Cancel stale visible-only tasks, keep pane state and renderer alive while practical | Cancel tasks/watchers, terminate workers, release webview/cache |

Persisted vs runtime state:

| Thing | Persisted | Runtime |
| --- | --- | --- |
| Pane content record | yes | yes |
| Ghostty surface | no | yes |
| Shell/SSH process | no | yes |
| WKWebView | no | yes |
| Diff cache/tasks | no | yes |
| cwd/url/repo/file context | yes | yes |

Bonsplit event handling:

| Event | Ibudo behavior |
| --- | --- |
| Bonsplit switches pane content tab | Do not destroy runtime. Hide/unfocus previous, show/focus next. |
| Bonsplit moves tab to another pane slot | Runtime follows pane content id. Do not recreate. |
| Bonsplit closes tab | Ask Ibudo lifecycle manager to close pane content. |
| Bonsplit closes pane slot | Close or move contained pane contents according to the action. |
| Workspace tab hidden | Keep live runtimes, but hide/unfocus visible surfaces. |
| App quit | Persist records, then tear down runtimes. |

Reference lessons:

- cmux tests show closed native views must not be re-adopted, stale terminal hosts should ignore immediate visible updates, and hidden workspaces/panels should not be treated as destroyed.
- macterm owns `GhosttyTerminalNSView` on the pane model and explicitly destroys the surface when the pane is removed.
- muxy uses a `TerminalViewRegistry` keyed by pane id to create/reuse terminal views and explicitly tear them down.
- muxy docs warn that cached `NSView` reuse from `makeNSView` is fragile unless the host lifecycle is designed for it.
