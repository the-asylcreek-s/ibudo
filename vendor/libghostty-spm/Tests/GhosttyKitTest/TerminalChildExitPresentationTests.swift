@testable import GhosttyTerminal
import Foundation
import GhosttyKit
import Testing
#if canImport(AppKit) && !canImport(UIKit)
import AppKit

@MainActor
struct TerminalChildExitPresentationTests {
    @Test(arguments: [Set<UInt32>(), Set<UInt32>([255])])
    func callbackReturnsPresentationPolicy(codes: Set<UInt32>) throws {
        let controller = TerminalController()
        let delegate = ExitPresentationDelegate()
        let bridge = TerminalCallbackBridge(delegate: delegate)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
        let surface = try makeSurface(
            controller: controller, bridge: bridge, view: view, session: session, codes: codes)
        defer {
            ghostty_surface_free(surface)
            controller.remove(bridge)
            withExtendedLifetime(session) {}
        }
        let target = surfaceTarget(surface)
        for code: UInt32 in [0, 42, 255, 255] {
            let handled = terminalControllerActionCallback(
                appPtr: controller.app, target: target, action: childExitAction(code)
            )
            #expect(handled == codes.contains(code))
        }
        #expect(delegate.codes == [0, 42, 255, 255])
        #expect(!terminalControllerActionCallback(
            appPtr: controller.app, target: target,
            action: ghostty_action_s(tag: GHOSTTY_ACTION_RING_BELL, action: ghostty_action_u())
        ))
    }

    @Test func backgroundCallbackReturnsBeforeMainActorDelivery() async throws {
        let controller = TerminalController()
        let delegate = ExitPresentationDelegate()
        let bridge = TerminalCallbackBridge(delegate: delegate)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
        let surface = try makeSurface(
            controller: controller, bridge: bridge, view: view, session: session, codes: [255])
        defer {
            ghostty_surface_free(surface)
            controller.remove(bridge)
            withExtendedLifetime(session) {}
        }
        nonisolated(unsafe) let app = controller.app
        nonisolated(unsafe) let target = surfaceTarget(surface)
        let handled = await Task.detached {
            terminalControllerActionCallback(appPtr: app, target: target, action: childExitAction(255))
        }.value
        #expect(handled)
        for _ in 0..<20 where delegate.codes.isEmpty {
            await Task.yield()
        }
        #expect(delegate.codes == [255])
    }

    @Test func presentationPolicyParticipatesInConfigurationEquivalence() {
        #expect(!TerminalSurfaceOptions().isEquivalent(
            to: .init(hostPresentedChildExitCodes: [255])
        ))
    }
}

@MainActor
private func makeSurface(
    controller: TerminalController,
    bridge: TerminalCallbackBridge,
    view: NSView,
    session: InMemoryTerminalSession,
    codes: Set<UInt32>
) throws -> ghostty_surface_t {
    try try #require(controller.createSurface(
        bridge: bridge,
        configuration: .init(backend: .inMemory(session), hostPresentedChildExitCodes: codes)
    ) { config in
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(
            nsview: Unmanaged.passUnretained(view).toOpaque()
        ))
    })
}

private func surfaceTarget(_ surface: ghostty_surface_t) -> ghostty_target_s {
    var target = ghostty_target_s()
    target.tag = GHOSTTY_TARGET_SURFACE
    target.target.surface = surface
    return target
}

private func childExitAction(_ code: UInt32) -> ghostty_action_s {
    var payload = ghostty_action_u()
    payload.child_exited = ghostty_surface_message_childexited_s(exit_code: code, timetime_ms: 12)
    return ghostty_action_s(tag: GHOSTTY_ACTION_SHOW_CHILD_EXITED, action: payload)
}

@MainActor
private final class ExitPresentationDelegate: TerminalSurfaceChildExitDelegate {
    var codes: [UInt32] = []
    func terminalDidReceiveChildExit(exitCode: UInt32, runtimeMilliseconds: UInt64) {
        codes.append(exitCode)
    }
}
#endif
