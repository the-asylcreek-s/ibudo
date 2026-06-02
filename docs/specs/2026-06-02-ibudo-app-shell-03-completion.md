# Ibudo App Shell 03 Completion Evidence

Date: 2026-06-02

## Evidence

```text
Red test:
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-red-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: FAIL, expected.
Failure: unable to resolve module dependency: 'IbudoCore'

Core target verification:
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-core-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

Final test:
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-shell-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

Final test after runtime launch cleanup:
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-final-derived-2 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

Fresh final verification:
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-final-derived-3 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

Final build:
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-app-shell-03-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Result: PASS

Runtime launch:
open -n /tmp/ibudo-app-shell-03-derived/Build/Products/Debug/Ibudo.app
Result: command returned success.
Process-list inspection was unavailable because pgrep failed with: sysmond service not found.
One subsequent XCTest run failed while the manually launched app was still present. After quitting Ibudo with AppleScript, the same test command passed.
```

## Module Boundaries

Initial compile targets:

```text
IbudoCore
IbudoAppShell
Ibudo
IbudoTests
```

Source ownership:

```text
IbudoCore/
  Actions/
  Diagnostics/
  Identity/
  ModuleBoundaries/
  PaneContext/

IbudoAppShell/
  AppChrome/
  Lifecycle/
  Theme/
  Windowing/

Ibudo/
  Assets.xcassets/
  IbudoApp.swift
```

Future subsystem targets were documented in `IbudoCore.ModuleBoundaryDescriptor.futureModules` but were not created as empty Xcode targets.

## Scope Confirmation

`app-shell.03` added module boundaries and pure contracts only.

No Bonsplit integration, storage implementation, command dispatcher, terminal runtime, Git runtime, browser runtime, Activity Log persistence, bundled web renderer, or packaging work was added.
