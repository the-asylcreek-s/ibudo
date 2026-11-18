//
//  TerminalController+Callbacks.swift
//  libghostty-spm
//

import Foundation
import GhosttyKit

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

private enum TerminalCallbacks {
    static func wakeup(userdata: UnsafeMutableRawPointer?) {
        guard let userdata else { return }
        let controller = Unmanaged<TerminalController>.fromOpaque(userdata)
            .takeUnretainedValue()
        // Ghostty may wake us while drawing holds a lock. Always defer the tick
        // so processing selection autoscroll cannot re-enter Ghostty under that lock.
        DispatchQueue.main.async {
            controller.handleWakeup()
        }
    }

    static func action(
        appPtr: ghostty_app_t?,
        target: ghostty_target_s,
        action: ghostty_action_s
    ) -> Bool {
        guard let appPtr else { return false }
        guard ghostty_app_userdata(appPtr) != nil else { return false }
        guard target.tag == GHOSTTY_TARGET_SURFACE else { return false }
        guard let surfacePtr = target.target.surface else { return false }
        guard let bridgePtr = ghostty_surface_userdata(surfacePtr) else { return false }

        let bridge = Unmanaged<TerminalCallbackBridge>
            .fromOpaque(bridgePtr)
            .takeUnretainedValue()
        return terminalDispatchAction(action, to: bridge)
    }

    static func closeSurface(
        userdata: UnsafeMutableRawPointer?,
        processAlive: Bool
    ) {
        guard let userdata else { return }
        let bridge = Unmanaged<TerminalCallbackBridge>
            .fromOpaque(userdata)
            .takeUnretainedValue()
        terminalRunOnMain {
            bridge.handleClose(processAlive: processAlive)
        }
    }

    static func writeClipboard(
        userdata _: UnsafeMutableRawPointer?,
        clipboard _: ghostty_clipboard_e,
        contents: UnsafePointer<ghostty_clipboard_content_s>?,
        contentsLen: Int,
        confirm: Bool
    ) {
        guard !confirm else { return }
        guard contentsLen > 0 else { return }
        guard let content = contents?.pointee else { return }
        guard let data = content.data else { return }
        let string = String(cString: data)

        #if canImport(UIKit)
            UIPasteboard.general.string = string
        #elseif canImport(AppKit)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(string, forType: .string)
        #endif
    }

    static func readClipboard(
        userdata: UnsafeMutableRawPointer?,
        clipboard _: ghostty_clipboard_e,
        opaquePtr: UnsafeMutableRawPointer?
    ) -> Bool {
        guard let userdata, let opaquePtr else { return false }

        let bridge = Unmanaged<TerminalCallbackBridge>
            .fromOpaque(userdata)
            .takeUnretainedValue()
        guard let surface = bridge.rawSurface else { return false }

        #if canImport(UIKit)
            let string = UIPasteboard.general.string
        #elseif canImport(AppKit)
            let string = NSPasteboard.general.string(forType: .string)
        #endif

        guard let string else {
            TerminalDebugLog.log(.input, "clipboard paste read empty")
            return false
        }
        TerminalDebugLog.log(
            .input,
            "clipboard paste read bytes=\(string.utf8.count) lines=\(TerminalInputText.lineCount(in: string))"
        )
        string.withCString { cString in
            ghostty_surface_complete_clipboard_request(surface, cString, opaquePtr, false)
        }
        TerminalDebugLog.log(.input, "clipboard paste complete")
        return true
    }

    static func confirmReadClipboard(
        userdata: UnsafeMutableRawPointer?,
        string: UnsafePointer<CChar>?,
        opaquePtr: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        guard let userdata, let string, let opaquePtr else { return }

        let bridge = Unmanaged<TerminalCallbackBridge>
            .fromOpaque(userdata)
            .takeUnretainedValue()
        guard let surface = bridge.rawSurface else { return }

        if request == GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ {
            // Empty data denies disclosure; confirmed=false would request confirmation again.
            ghostty_surface_complete_clipboard_request(surface, "", opaquePtr, true)
            return
        }

        let text = String(cString: string)
        // Clipboard callbacks run synchronously from main-thread input or the app tick.
        nonisolated(unsafe) let requestState = opaquePtr
        nonisolated(unsafe) let requestSurface = surface
        MainActor.assumeIsolated {
            // Register before deferring the prompt so teardown can complete against the live surface.
            let id = bridge.trackClipboardRequest { text, confirmed in
                text.withCString { cString in
                    ghostty_surface_complete_clipboard_request(requestSurface, cString, requestState, confirmed)
                }
            }

            // Prompt after Ghostty's callback unwinds.
            DispatchQueue.main.async {
                guard bridge.hasClipboardRequest(id) else { return }
                var approved = false
                #if canImport(AppKit) && !canImport(UIKit)
                    if request == GHOSTTY_CLIPBOARD_REQUEST_PASTE {
                        let alert = NSAlert()
                        alert.messageText = "Paste potentially unsafe text?"
                        alert.informativeText = "This text may execute commands in the terminal.\n\n"
                            + String(text.prefix(500)).debugDescription
                        alert.addButton(withTitle: "Paste")
                        alert.addButton(withTitle: "Cancel")
                        alert.buttons.first?.keyEquivalent = ""
                        approved = alert.runModal() == .alertFirstButtonReturn
                    }
                #endif
                // Teardown may have consumed the request while the modal was open.
                bridge.completeClipboardRequest(id, text: approved ? text : "", confirmed: approved)
            }
        }
    }
}

func terminalControllerWakeupCallback(userdata: UnsafeMutableRawPointer?) {
    TerminalCallbacks.wakeup(userdata: userdata)
}

func terminalControllerActionCallback(
    appPtr: ghostty_app_t?,
    target: ghostty_target_s,
    action: ghostty_action_s
) -> Bool {
    TerminalCallbacks.action(appPtr: appPtr, target: target, action: action)
}

func terminalControllerCloseSurfaceCallback(
    userdata: UnsafeMutableRawPointer?,
    processAlive: Bool
) {
    TerminalCallbacks.closeSurface(userdata: userdata, processAlive: processAlive)
}

func terminalControllerWriteClipboardCallback(
    userdata: UnsafeMutableRawPointer?,
    clipboard: ghostty_clipboard_e,
    contents: UnsafePointer<ghostty_clipboard_content_s>?,
    contentsLen: Int,
    confirm: Bool
) {
    TerminalCallbacks.writeClipboard(
        userdata: userdata,
        clipboard: clipboard,
        contents: contents,
        contentsLen: contentsLen,
        confirm: confirm
    )
}

func terminalControllerReadClipboardCallback(
    userdata: UnsafeMutableRawPointer?,
    clipboard: ghostty_clipboard_e,
    opaquePtr: UnsafeMutableRawPointer?
) -> Bool {
    TerminalCallbacks.readClipboard(
        userdata: userdata,
        clipboard: clipboard,
        opaquePtr: opaquePtr
    )
}

func terminalControllerConfirmReadClipboardCallback(
    userdata: UnsafeMutableRawPointer?,
    string: UnsafePointer<CChar>?,
    opaquePtr: UnsafeMutableRawPointer?,
    request: ghostty_clipboard_request_e
) {
    TerminalCallbacks.confirmReadClipboard(
        userdata: userdata,
        string: string,
        opaquePtr: opaquePtr,
        request: request
    )
}

@discardableResult
func terminalDispatchAction(_ action: ghostty_action_s, to bridge: TerminalCallbackBridge) -> Bool {
    if action.tag == GHOSTTY_ACTION_OPEN_URL {
        // Copy the borrowed bytes before returning to Ghostty or dispatching to the main thread.
        let payload = action.action.open_url
        let ghosttyFile = payload.kind != GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN
        if let pointer = payload.url, payload.len > 0,
           let text = String(bytes: UnsafeRawBufferPointer(start: pointer, count: Int(payload.len)), encoding: .utf8) {
            // Link clicks arrive with Ghostty's renderer lock held; never prompt inline.
            DispatchQueue.main.async {
                terminalOpenExternalURL(text, ghosttyFile: ghosttyFile)
            }
        }
        // Invalid or declined URLs are handled too: never run Ghostty's fallback opener.
        return true
    }
    let handled = action.tag == GHOSTTY_ACTION_SHOW_CHILD_EXITED
        && bridge.hostPresentedChildExitCodes.contains(action.action.child_exited.exit_code)
    terminalRunOnMain {
        bridge.handleAction(action)
    }
    return handled
}
