# Ibudo File Preview Syntax Highlighting Research

Date: 2026-07-01

Purpose: evaluate how Ibudo should add syntax highlighting to read-only local
file preview panes without regressing open time, scrolling, wrapping, selection,
or large-file behavior.

## Recommendation

Keep Ibudo's current `NSTextView` host and add an Ibudo-owned syntax
highlighting boundary. Do not replace the preview with STTextView, Neon, Shiki,
or a TextMate runtime for the first version.

Recommended path:

1. Ship a small built-in highlighter first.
   - Highlight only already-loaded preview text.
   - Use color-only token styles.
   - Use `NSLayoutManager` temporary attributes.
   - Gate by byte and line count.
   - Fall back to plain text when unknown, too large, or slow.
2. Add a Tree-sitter backend after the boundary is stable.
   - Use `tree-sitter/swift-tree-sitter`.
   - Parse off-main.
   - Return `NSRange` token spans.
   - Apply attributes on the main thread.
   - Drop stale results by preview generation.
3. Add viewport/range-based highlighting only if profiling shows whole-preview
   highlighting is still too expensive within Ibudo's truncation caps.

The first implementation should be boring: plain text appears immediately,
highlighting arrives later, and failure is invisible.

## Current Ibudo Constraints

- Text preview is read-only.
- File content is already bounded/truncated.
- Text host is AppKit `NSTextView` in
  `IbudoAppShell/FilePreview/FilePreviewTextView.swift`.
- Current preview behavior includes line numbers, horizontal scrolling, line
  wrapping, selection, find panel support, truncation banner, and top-left reset.
- Highlighting must not change layout metrics.
- User-owned UI verification remains the visual acceptance path.

## Apple/TextKit Findings

Apple's current APIs support this without a TextKit rewrite.

- `NSLayoutManager` temporary attributes are the best fit for syntax colors in
  the existing TextKit 1 host. Apple lists coloring keywords in a programming
  language as a temporary-attribute use case.
- `NSTextStorage` stored attributes also work, but attribute edits participate
  in text storage editing notifications and can invalidate layout. Use stored
  attributes only for base text, not first-pass syntax colors.
- TextKit 2 calls these rendering attributes and has a stronger viewport model,
  but Ibudo does not need a TextKit 2 migration for this task.
- Apply UI/text attributes on the main thread. Background work should parse an
  immutable string snapshot and return ranges plus token styles.
- If stored text attributes ever become necessary, batch them with
  `beginEditing` and `endEditing`.

Useful sources:

- Apple Text Attributes:
  https://developer.apple.com/library/archive/documentation/TextFonts/Conceptual/CocoaTextArchitecture/TextAttributes/AboutTextAttributes.html
- Apple Text Editing, batch editing:
  https://developer.apple.com/library/archive/documentation/TextFonts/Conceptual/CocoaTextArchitecture/TextEditing/TextEditing.html
- Apple Thread Safety Summary:
  https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/Multithreading/ThreadSafetySummary/ThreadSafetySummary.html
- WWDC 2021, Meet TextKit 2:
  https://developer.apple.com/videos/play/wwdc2021/10061/
- WWDC 2022, TextKit and text views:
  https://developer.apple.com/videos/play/wwdc2022/10090/

## Zed Findings

Zed uses Tree-sitter languages plus query captures, but its editor pipeline is
larger than Ibudo needs.

Local checkout inspected: `/Users/asyl/Documents/zed` at `e783b2f063`.

Relevant local references:

- Language config names languages, grammars, and match rules:
  `/Users/asyl/Documents/zed/crates/language_core/src/language_config.rs:27`
- Language registry stores loaded languages and native/WASM grammars:
  `/Users/asyl/Documents/zed/crates/language/src/language_registry.rs:38`
  and `:442`
- Query file prefixes include `highlights`, `injections`, and `brackets`:
  `/Users/asyl/Documents/zed/crates/language_core/src/queries.rs:5`
- Grammar compiles Tree-sitter highlight queries and records captures:
  `/Users/asyl/Documents/zed/crates/language_core/src/grammar.rs:368`
- Theme lookup maps dotted capture names through fallback prefixes:
  `/Users/asyl/Documents/zed/crates/syntax_theme/src/syntax_theme.rs:78`
- Syntax map reuses old trees and computes changed ranges:
  `/Users/asyl/Documents/zed/crates/language/src/syntax_map.rs:680`
  and `:750`
- Highlight queries can be byte-range limited:
  `/Users/asyl/Documents/zed/crates/language/src/syntax_map.rs:1127`
- Parse timeout is implemented with Tree-sitter progress callbacks:
  `/Users/asyl/Documents/zed/crates/language/src/syntax_map.rs:1502`
- Rendering requests visible display rows and highlights only those rows:
  `/Users/asyl/Documents/zed/crates/editor/src/element.rs:3029`
  and `:8104`

Lessons for Ibudo:

- Syntax ranges should stay in buffer/string coordinates.
- Wrapping and line numbers should remain display/layout concerns.
- Tree-sitter is not free; Zed controls cost with async parsing, timeouts,
  range-limited queries, visible-row rendering, and fallback paths.
- Ibudo can start simpler because preview text is read-only and bounded.

## STTextView Findings

STTextView does not make syntax highlighting free.

- STTextView core advertises syntax highlighting via plugin, not built-in core
  highlighting.
- The maintained example is `STTextView-Plugin-Neon`, which uses Tree-sitter
  and Neon.
- STTextView's plugin events include text-change hooks and viewport layout
  hooks.
- Neon applies TextKit 2 rendering attributes.
- Neon brings a real dependency bundle: STTextView, Neon, SwiftTreeSitter, and
  many Tree-sitter parser/query targets.
- STTextView's viewport model is useful, but the author has discussed tricky
  large-document and estimated-height behavior around TextKit 2 viewport layout.
- Neon still performs initial whole-content parsing and has notes about repeated
  whole-string reads being expensive for large documents.

Relevant sources:

- STTextView:
  https://github.com/krzyzanowskim/STTextView
- STTextView plugin protocol:
  https://github.com/krzyzanowskim/STTextView/blob/0ca8960392e3f0b6049dafaa1b436e0a6cca968c/Sources/STTextViewAppKit/Plugin/STPlugin.swift#L6-L19
- STTextView plugin events:
  https://github.com/krzyzanowskim/STTextView/blob/0ca8960392e3f0b6049dafaa1b436e0a6cca968c/Sources/STTextViewAppKit/Plugin/STPluginEvents.swift#L7-L44
- STTextView viewport delegate:
  https://github.com/krzyzanowskim/STTextView/blob/0ca8960392e3f0b6049dafaa1b436e0a6cca968c/Sources/STTextViewAppKit/STTextView+NSTextViewportLayoutControllerDelegate.swift#L53-L118
- Neon plugin:
  https://github.com/krzyzanowskim/STTextView-Plugin-Neon
- Neon AppKit interface applying rendering attributes:
  https://github.com/krzyzanowskim/STTextView-Plugin-Neon/blob/5a30db4ce7908a5414e7b499e2379bdc49991cd1/Sources/STPluginNeonAppKit/STTextViewSystemInterface.swift#L17-L40
- Neon package dependency list:
  https://github.com/krzyzanowskim/STTextView-Plugin-Neon/blob/5a30db4ce7908a5414e7b499e2379bdc49991cd1/Package.swift#L14-L89

Recommendation from this track: copy concepts, not the dependency. STTextView is
worth revisiting only if Ibudo later needs an editable code surface.

## Library Options

| Option | Fit | Range/incremental model | Coverage | Risk |
| --- | --- | --- | --- | --- |
| Tree-sitter + SwiftTreeSitter | Best long-term native backend | Incremental parse, range queries, `NSRange` output | Good with selected parsers | Integration and parser packaging work |
| Simple tokenizer | Best first ship path | Line/range scoped by design | Limited | Lower accuracy |
| Splash | Small Swift-only fallback | Whole string | Swift-focused | Not broad enough |
| HighlighterSwift / Highlightr | Quick broad coverage | Whole document | Broad highlight.js coverage | JSCore/maintenance/perf jitter |
| Shiki | Strong static highlighting | Mostly whole snippet/document, partial grammar state exists | Excellent TextMate coverage | JS/WASM/Oniguruma packaging in native app |
| TextMate runtime | Accurate ecosystem | Line/state based conceptually | Excellent | Oniguruma/runtime/theme complexity |

Useful sources:

- SwiftTreeSitter:
  https://github.com/tree-sitter/swift-tree-sitter
- Tree-sitter Swift Package Index:
  https://swiftpackageindex.com/tree-sitter/tree-sitter
- Splash:
  https://github.com/JohnSundell/Splash
- HighlighterSwift:
  https://github.com/smittytone/HighlighterSwift
- Highlightr:
  https://github.com/raspu/Highlightr
- Highlight.js language coverage:
  https://highlightjs.org/
- Shiki install/performance docs:
  https://shiki.style/guide/install
  and https://shiki.style/guide/best-performance
- Shiki grammar state:
  https://shiki.style/guide/grammar-state
- VS Code TextMate syntax guide:
  https://code.visualstudio.com/api/language-extensions/syntax-highlight-guide

## Proposed Ibudo Design

Add a new syntax-highlighting boundary below `IbudoAppShell`, not directly in
the view.

Suggested model:

```text
FilePreviewTextContent
  -> SyntaxHighlightLanguageDetector
  -> SyntaxHighlightService
  -> [SyntaxHighlightSpan]
  -> FilePreviewTextHost applies temporary attributes
```

Core value types:

```text
SyntaxHighlightLanguage
SyntaxHighlightTokenKind
SyntaxHighlightSpan(range: NSRange, kind: SyntaxHighlightTokenKind)
SyntaxHighlightResult(contentID, language, spans, status)
SyntaxHighlightPolicy(byteLimit, lineLimit, enabledExtensions)
```

Runtime rules:

- Text view receives plain string first.
- Highlighter receives immutable string snapshot plus content generation.
- Parser/tokenizer runs off-main.
- Main thread applies foreground color temporary attributes.
- Stale generations are ignored.
- Unknown files, oversized files, parser failures, and timeouts stay plain.

TextKit rules:

- Apply only foreground color in v1.
- Avoid token fonts, paragraph styles, backgrounds, and attachments.
- Do not turn the preview into a stored rich-text document.
- Do not block `updateNSView`.
- Clear temporary attributes on content change and when highlighting is disabled.

Policy gates:

- Highlight only loaded preview text, never the original full file beyond the
  truncation cap.
- Start with a smaller syntax-highlight cap than the text preview cap.
- Add runtime trace fields for highlight status, language, byte count, span
  count, parse duration, apply duration, and fallback reason.

## First Implementation Slice

Recommended first slice:

- Add the syntax-highlighting contracts and policy.
- Add a cheap tokenizer for JSON-like, TOML/YAML-like, shell comments, strings,
  numbers, and a small Swift keyword/comment/string pass.
- Add color palette mapping to existing Ibudo theme colors.
- Apply temporary attributes after first render.
- Add diagnostics/traces for skipped and completed highlighting.
- Keep Tree-sitter out of the first patch.

This gives runtime evidence before adding parser dependencies.

## Follow-Up Tree-Sitter Slice

After the built-in path is proven safe:

- Add `SwiftTreeSitter` behind the existing boundary.
- Add parsers for a tiny allowlist first: Swift, JSON, Markdown, JavaScript or
  TypeScript, YAML or TOML.
- Add parse timeout and language-specific fallback.
- Add capture-name-to-token-kind mapping.
- Keep the simple tokenizer as fallback.

## Open Decisions

- Exact byte and line limits for syntax highlighting.
- Whether highlighting should be enabled by default or behind a preview toolbar
  toggle initially.
- Whether the first slice should target only structured config files or include
  Swift keywords.
- Whether Tree-sitter parser dependencies should be vendored, SwiftPM packages,
  or build-generated artifacts.
- How much runtime telemetry is required before expanding language support.
