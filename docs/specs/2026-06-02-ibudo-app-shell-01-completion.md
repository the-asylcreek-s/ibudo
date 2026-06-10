# Ibudo App Shell 01 Completion Evidence

Date: 2026-06-02

## Evidence

```text
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
Result: PASS

xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -derivedDataPath /tmp/ibudo-app-shell-01-derived CODE_SIGNING_ALLOWED=NO
Result: PASS

Runtime launch:
/tmp/ibudo-app-shell-01-derived/Build/Products/Debug/Ibudo.app opened one native window titled Ibudo.

Lifecycle log observations:
app.did_finish_launching
window.main.did_close
app.will_terminate
```

## Scope Confirmation

The first window used the static Gruvbox/Maple Mono visual baseline and Liquid Glass-ready material/window policy.

No workspaces, tabs, panes, terminal runtime, storage, restore, command registry, settings, keymaps, theme picker, or legacy private compositor blur were added.
