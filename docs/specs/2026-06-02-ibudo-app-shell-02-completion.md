# Ibudo App Shell 02 Completion Evidence

Date: 2026-06-02

## Evidence

```text
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-02-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

Runtime launch:
/tmp/ibudo-app-shell-02-derived/Build/Products/Debug/Ibudo.app opened one native window titled Ibudo.

Visual observation:
The user-provided screenshot showed workspace sidebar, context header, tab strip, pane canvas, right sidebar, composer drawer, and status bar rendered without content overlap at the default desktop size.

Current status note:
Later app-shell work hides workspace creation/management controls behind one predefined workspace and moves visible tab chrome to native macOS titlebar tabs. The sidebar/header observation above is historical evidence for this task, not current UI guidance.

Lifecycle:
Existing app-shell.01 lifecycle tests continued to pass. Runtime close/quit lifecycle logs were not re-captured for this task.
```

## Scope Confirmation

The shell rendered polished inert app chrome with truthful empty and unavailable states.

No Bonsplit integration, workspace model, tab model, terminal runtime, SSH runtime, browser pane, file preview pane, Changes pane, storage, restore, command registry, keymaps, sidebar data, panel retargeting, composer send behavior, settings, or legacy private compositor blur was added.
