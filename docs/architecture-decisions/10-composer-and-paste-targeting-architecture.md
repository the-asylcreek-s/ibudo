# Composer And Paste Targeting Architecture

Status: agreed.

- The composer is a first-class app surface, not a terminal-only input.
- The composer is scoped to the current workspace tab.
- Composer drafts are session-only for now.
- The composer is not bound to a cwd.
- The focused input-capable surface is resolved at send time.
- There is no target pinning for now.
- The composer always produces the same structured text payload regardless of target.
- Initial delivery is paste-only.
- Target adapters handle paste mechanics only.
- After a successful send, the body, image attachments, and comment chips are cleared.
- After a failed send, the draft is preserved and the error is surfaced.

Draft model:

```text
ComposerDraft
  bodyText
  imageAttachments
  commentChips
  sendOptions
  focusVersion
```

Target model:

```text
PasteTarget
  id
  kind
  displayName
  capabilities
  focusVersion
```

Target capabilities:

| Capability | Purpose |
| --- | --- |
| `acceptsText` | Target can receive text |
| `acceptsPaste` | Target can receive paste-style insertion |
| `needsTerminalPasteEncoding` | Target requires bracketed paste and control-byte handling |
| `canAppendReturn` | Target can receive an optional return after paste |
| `canClearPendingInput` | Target can clear current input before paste |

Supported initial targets:

| Target | Behavior |
| --- | --- |
| Terminal pane | Paste structured text through terminal-safe paste handling |
| SSH terminal pane | Paste structured text through the SSH terminal surface |
| Native app text input | Insert structured text through native input/responder handling |
| Browser input | Deferred until WKWebView input targeting is implemented |

Structured output format:

```text
<body text>

Images:
- /absolute/path/to/image.png

Comments:
- /absolute/path/to/file.swift:L10-L14
  <comment text>
```

Output rules:

- Empty sections are omitted.
- Image attachments serialize to an `Images:` section with file paths.
- Comment chips serialize to a `Comments:` section with file path, line/range, and comment text.
- The preview, if shown, displays the exact outgoing text.
- The preview does not change send semantics.

Paste behavior:

- Terminal and SSH paste must use terminal-safe paste semantics.
- Bracketed paste mode must be respected when available.
- Unsafe terminal control bytes must be sanitized.
- Pasting into a running command is allowed.
- Automatic return is a send option, not the default hidden behavior.
- Text paste should not mutate the system clipboard when a direct paste API is available.
- If a future target requires the system pasteboard, Ibudo must preserve and restore the clipboard.

Focus behavior:

- The current focused target wins over workspace-level context.
- Changing focused panes before send changes the send target.
- Cwd-dependent panels follow focused terminal/SSH panes, but the composer does not.
- If the focused surface cannot accept text, the send is blocked and the draft is preserved.

Activity log:

- Record composer send success/failure.
- Record target kind, attachment count, and comment count.
- Do not log the full message body by default.

Reference lessons:

- Warp keeps compose state transient and protects explicit user choices from implicit environment updates.
- Warp treats rich input as a real focusable surface with attachments, drop handling, and target-aware rendering.
- Warp's attached context model supports explicit clear/remove affordances.
- Zed keeps editor text, mentions, attachments, and capabilities as structured state.
- cmux emphasizes focused-surface precedence over workspace-level matches.
- Ghostty paste handling shows that terminal paste requires bracketed paste and control-byte safety.
- muxy's rich input model validates a small text-plus-attachments draft model, placeholder expansion, pasteboard preservation, and serialization tests.
