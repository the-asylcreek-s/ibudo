import AppKit
import Bonsplit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
struct RuntimeLaunchFocusAssembly {
  let traceRecorder: FocusTransitionTraceRecorder
  let coordinator: FocusTransitionCoordinator
}

@MainActor
struct RuntimeLaunchFocusDependencies {
  let foundation: RuntimeLaunchFoundationAssembly
  let terminal: TerminalRuntimeCompositionAssembly
  let browser: BrowserRuntimeAssembly
  let earlyHandlers: RuntimeLaunchEarlyActionHandlerAssembly
  let persistence: RuntimeLaunchPersistenceAssembly
}

@MainActor
enum RuntimeFocusComposition {
  static func makeFocus(
    _ dependencies: RuntimeLaunchFocusDependencies
  ) -> RuntimeLaunchFocusAssembly {
    Builder(dependencies: dependencies).assembly
  }

  @MainActor
  private struct Builder {
    let dependencies: RuntimeLaunchFocusDependencies

    var assembly: RuntimeLaunchFocusAssembly {
      let foundation = dependencies.foundation
      let terminal = dependencies.terminal
      let browser = dependencies.browser
      let earlyHandlers = dependencies.earlyHandlers
      let persistence = dependencies.persistence
      let runtimeTraceRecorder = foundation.traceRecorder
      let controllerReference = foundation.controllerReference
      let terminalRuntimeRegistry = terminal.registryAssembly.registry
      let bonsplitWorkspaceTabSurfaceRegistry = foundation.surfaceRegistry
      let workspaceRuntimeAccess = persistence.workspaceRuntimeAccess
      let paneKeyboardFocusState = persistence.paneKeyboardFocusState
      let workspaceTabStoreForContext = earlyHandlers.workspaceTabStore
      let focusTraceRecorder = FocusTransitionTraceRecorder(traceRecorder: runtimeTraceRecorder)
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
        focusTraceRecorder.recordRouteContext(attributes: attributes)
        if case .string(let diagnosticCode) = attributes["diagnostic.code"] {
          focusTraceRecorder.recordDivergenceDetected(
            diagnosticCode: diagnosticCode,
            attributes: attributes
          )
        }
      }
      CommandPaletteFocusDiagnostics.recordLifecycle = { event, attributes in
        runtimeTraceRecorder.startSpan(
          name: "palette.focus.\(event)", category: .palette, attributes: attributes
        ).finish(status: .succeeded)
      }
      CommandPaletteFocusDiagnostics.recordFirstResponderRequest = { attributes, status in
        focusTraceRecorder.recordFirstResponderRequest(attributes: attributes, status: status)
      }
      func focusTerminalRuntimeIfNeeded(
        paneID: PaneContentID,
        tabID: WorkspaceTabID,
        store: WorkspaceTabStore,
        intendedWindowID: String? = nil
      ) {
        guard
          store.tabs
            .first(where: { $0.id == tabID })?
            .paneContents
            .first(where: { $0.id == paneID })?
            .kind
            .isTerminalLike == true
        else {
          return
        }
        terminalRuntimeRegistry.focus(paneID, intendedWindowID: intendedWindowID)
      }
      func focusDiffRuntimeIfNeeded(
        paneID: PaneContentID,
        tabID: WorkspaceTabID,
        store: WorkspaceTabStore,
        intendedWindowID: String?
      ) {
        guard
          store.tabs
            .first(where: { $0.id == tabID })?
            .paneContents
            .first(where: { $0.id == paneID })?
            .kind == .diff
        else {
          return
        }
        let resolvedWindowID =
          foundation.runtimeReference.runtime?.focusTransitionCoordinator.resolvedWindowID(
            intendedWindowID)
          ?? intendedWindowID
        _ = foundation.runtimeReference.runtime?.diffRuntimeCoordinator.realizeFocus(
          for: paneID,
          intendedWindowID: resolvedWindowID)
      }
      func focusFilePreviewIfNeeded(
        paneID: PaneContentID,
        tabID: WorkspaceTabID,
        store: WorkspaceTabStore,
        intendedWindowID: String?
      ) {
        guard
          store.tabs
            .first(where: { $0.id == tabID })?
            .paneContents
            .first(where: { $0.id == paneID })?
            .kind == .filePreview
        else {
          return
        }
        let resolvedWindowID =
          foundation.runtimeReference.runtime?.focusTransitionCoordinator.resolvedWindowID(
            intendedWindowID)
          ?? intendedWindowID
        _ = bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?
          .realizeInteractionFocus(
            paneContentID: paneID,
            intendedWindowID: resolvedWindowID
          )
      }
      let focusTransitionCoordinator = FocusTransitionCoordinator(
        dispatchPaneFocus: { paneID, context in
          let tabID =
            context.workspaceTab?.id ?? workspaceRuntimeAccess.selectedTabStore.selectedTabID
          let store =
            workspaceTabStoreForContext(context) ?? workspaceRuntimeAccess.selectedTabStore
          if bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID) == nil {
            guard
              let tab = store.tabs.first(where: { $0.id == tabID }),
              let pane = tab.paneContents.first(where: { $0.id == paneID })
            else {
              return .unavailable(
                ActionUnavailable(
                  reason: "Pane focus target is no longer available.",
                  diagnosticCode: "pane_focus_target_missing"
                ))
            }
            _ = store.selectPaneContent(paneID, in: tabID)
            if pane.kind.isTerminalLike {
              focusTerminalRuntimeIfNeeded(
                paneID: paneID,
                tabID: tabID,
                store: store,
                intendedWindowID: context.focusedWindowID
              )
            }
            if pane.kind == .browser {
              browser.focusRuntimeIfNeeded(
                paneID: paneID,
                tabID: tabID,
                store: store,
                intendedWindowID: foundation.runtimeReference.runtime?.focusTransitionCoordinator
                  .resolvedWindowID(context.focusedWindowID) ?? context.focusedWindowID
              )
            }
            focusDiffRuntimeIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: context.focusedWindowID)
            focusFilePreviewIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: context.focusedWindowID)
            return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
          }
          if let tab = store.tabs.first(where: { $0.id == tabID }),
            tab.focusState.selectedPaneContentID == paneID,
            let pane = tab.paneContents.first(where: { $0.id == paneID })
          {
            if pane.kind.isTerminalLike {
              focusTerminalRuntimeIfNeeded(
                paneID: paneID,
                tabID: tabID,
                store: store,
                intendedWindowID: context.focusedWindowID
              )
            }
            if pane.kind == .browser {
              browser.focusRuntimeIfNeeded(
                paneID: paneID,
                tabID: tabID,
                store: store,
                intendedWindowID: foundation.runtimeReference.runtime?.focusTransitionCoordinator
                  .resolvedWindowID(context.focusedWindowID) ?? context.focusedWindowID
              )
            }
            focusDiffRuntimeIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: context.focusedWindowID)
            focusFilePreviewIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: context.focusedWindowID)
            return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
          }
          let request = ActionRequest(
            id: "pane.focus",
            payload: [
              "workspace_tab_id": .string(tabID.rawValue),
              "pane_id": .string(paneID.rawValue),
            ]
          )
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          let result = PaneActionHandlers.dispatchFocus(
            target: target,
            store: store,
            terminalRuntimeRegistry: terminalRuntimeRegistry,
            surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
          )
          if case .succeeded = result {
            focusTerminalRuntimeIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: context.focusedWindowID
            )

            browser.focusRuntimeIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: foundation.runtimeReference.runtime?.focusTransitionCoordinator
                .resolvedWindowID(context.focusedWindowID) ?? context.focusedWindowID
            )
            focusDiffRuntimeIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: context.focusedWindowID)
            focusFilePreviewIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: context.focusedWindowID)
          }
          return result
        },
        dispatchPaneFocusWithoutDiagnostics: { paneID, context in
          let tabID =
            context.workspaceTab?.id ?? workspaceRuntimeAccess.selectedTabStore.selectedTabID
          let store =
            workspaceTabStoreForContext(context) ?? workspaceRuntimeAccess.selectedTabStore
          guard
            let tab = store.tabs.first(where: { $0.id == tabID }),
            tab.focusState.selectedPaneContentID == paneID,
            tab.paneContents.first(where: { $0.id == paneID })?.kind.isTerminalLike == true,
            terminalRuntimeRegistry.focus(
              paneID,
              intendedWindowID: context.focusedWindowID,
              recordsLifecycleDiagnostics: false)
          else {
            return .unavailable(
              ActionUnavailable(
                reason: "Pane focus target is no longer available.",
                diagnosticCode: "pane_focus_target_missing"
              ))
          }
          return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
        },
        terminalRuntimeFocusedPaneID: { terminalRuntimeRegistry.focusedPaneID },
        isCommandPaletteOpen: { controllerReference.controller?.isOpen == true },
        isComposerFocused: { AppShellRouteContextProvider.isComposerFocused() },
        traceRecorder: focusTraceRecorder,
        focusPresentationUpdater: { paneID, context in
          let tabID =
            context.workspaceTab?.id ?? workspaceRuntimeAccess.selectedTabStore.selectedTabID
          if let paneID {
            paneKeyboardFocusState.claim(paneID: paneID, tabID: tabID)
          } else {
            paneKeyboardFocusState.clear()
          }
          bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?
            .setKeyboardFocusedPaneContentID(paneID)
        },
        focusRevisionUpdater: { revision, paneID, context in
          let tabID =
            context.workspaceTab?.id ?? workspaceRuntimeAccess.selectedTabStore.selectedTabID
          bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?
            .setKeyboardFocusRevision(
              revision,
              paneContentID: paneID,
              intendedWindowID: context.focusedWindowID
            )
        },
        isPaneFocusRealized: { paneID, context in
          let paneKind =
            context.deliveryTargetPane?.id == paneID
            ? context.deliveryTargetPane?.kind
            : context.selectedPane?.id == paneID
              ? context.selectedPane?.kind
              : context.keyboardOwnerPane?.id == paneID
                ? context.keyboardOwnerPane?.kind
                : nil
          if paneKind?.isTerminalLike == true {
            return terminalRuntimeRegistry.focusedPaneID == paneID
              || terminalRuntimeRegistry.popup.paneIDs.contains(paneID)
          }
          if paneKind == .browser {
            let windowID =
              foundation.runtimeReference.runtime?.focusTransitionCoordinator.resolvedWindowID(
                context.focusedWindowID) ?? context.focusedWindowID
            if browser.addressFocusRegistry.isFocusRealized(
              paneID: paneID, intendedWindowID: windowID)
            {
              return true
            }
            guard let host = browser.runtimeStore.handle(for: paneID)?.webView.hostView,
              let window = host.window,
              windowID == nil || windowID == String(window.windowNumber)
            else { return false }
            return window.firstResponder === host
              || (window.firstResponder as? NSView)?.isDescendant(of: host) == true
              || isBrowserAddressTextInput(window.firstResponder, paneID: paneID)
          }
          if paneKind == .diff {
            let resolvedWindowID =
              foundation.runtimeReference.runtime?.focusTransitionCoordinator.resolvedWindowID(
                context.focusedWindowID)
              ?? context.focusedWindowID
            return foundation.runtimeReference.runtime?.diffRuntimeCoordinator.isFocusRealized(
              for: paneID,
              intendedWindowID: resolvedWindowID) == true
          }
          if paneKind == .filePreview {
            let tabID =
              context.workspaceTab?.id ?? workspaceRuntimeAccess.selectedTabStore.selectedTabID
            let resolvedWindowID =
              foundation.runtimeReference.runtime?.focusTransitionCoordinator.resolvedWindowID(
                context.focusedWindowID)
              ?? context.focusedWindowID
            return bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?
              .isInteractionFocusRealized(
                paneContentID: paneID,
                intendedWindowID: resolvedWindowID
              ) == true
          }
          return true
        },
        restorePaneResponder: { paneID, responder, window in
          guard let handle = browser.runtimeStore.handle(for: paneID),
            let view = responder as? NSView,
            view === handle.webView.hostView || view.isDescendant(of: handle.webView.hostView)
          else { return nil }
          guard handle.webView.hostView.window === window else { return false }
          return handle.webView.restoreFocus(to: responder) == .focused
        },
        cancelPendingPaneFocus: {
          browser.addressFocusRegistry.cancelPendingFocus()
          browser.pendingWebViewFocusRequests.cancelAll()
          terminalRuntimeRegistry.cancelPendingFocus()
          foundation.runtimeReference.runtime?.diffRuntimeCoordinator.cancelPendingFocus()
          bonsplitWorkspaceTabSurfaceRegistry.cancelPendingInteractionFocus()
        },
        currentActionContext: { context in
          guard let tabID = context.workspaceTab?.id else { return nil }
          if let current = workspaceRuntimeAccess.actionContext(
            tabID: tabID, focusedWindowID: context.focusedWindowID)
          {
            return current
          }
          // The whole tab closed, so the tab now shown takes over.
          guard foundation.runtimeReference.runtime?.workspaceServices.isLocal == true else {
            return nil
          }
          return workspaceRuntimeAccess.selectedActionContext(
            focusedWindowID: context.focusedWindowID)
        }
      )
      browser.addressFocusRegistry.focusRealized = {
        [weak focusTransitionCoordinator, pending = browser.pendingWebViewFocusRequests]
        paneID, windowID in
        pending.cancelAll()
        focusTransitionCoordinator?.realizePendingPaneFocus(paneID, windowID: windowID)
      }
      browser.pendingWebViewFocusRequests.focusRealized = {
        [weak focusTransitionCoordinator] paneID, windowID in
        focusTransitionCoordinator?.realizePendingPaneFocus(paneID, windowID: windowID)
      }
      terminalRuntimeRegistry.bindFocusRealizedHandler {
        [weak focusTransitionCoordinator] paneID, windowID in
        focusTransitionCoordinator?.realizePendingPaneFocus(paneID, windowID: windowID)
      }
      terminalRuntimeRegistry.bindObservedFocusEligibility { paneID in
        guard foundation.runtimeReference.runtime?.remoteServers.activeGraph == nil else {
          return false
        }
        guard let runtime = foundation.runtimeReference.runtime,
          let tabID = runtime.paneOwner(for: paneID)?.workspaceTabID,
          let surface = bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)
        else {
          return true
        }
        return surface.isVisiblePaneContentID(paneID)
      }
      bonsplitWorkspaceTabSurfaceRegistry.bindInteractionFocusRealized {
        [weak focusTransitionCoordinator] paneID, windowID in
        focusTransitionCoordinator?.realizePendingPaneFocus(paneID, windowID: windowID)
      }
      AppShellRouteContextProvider.focusTransitionCoordinator = focusTransitionCoordinator
      return RuntimeLaunchFocusAssembly(
        traceRecorder: focusTraceRecorder,
        coordinator: focusTransitionCoordinator
      )
    }
  }
}
