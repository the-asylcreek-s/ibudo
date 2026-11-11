import AppKit
import Foundation
import GhosttyKit
@testable import GhosttyTerminal
import Testing

struct TerminalHardwareKeyRouterTests {
    @Test
    func `routes UI kit arrow keys directly for in memory backends`() {
        let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x50,
                backend: .inMemory(session)
            ) == .data(Data("\u{1B}[D".utf8))
        )
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x52,
                backend: .inMemory(session)
            ) == .data(Data("\u{1B}[A".utf8))
        )
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x2A,
                backend: .inMemory(session)
            ) == .data(Data([0x7F]))
        )
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x2B,
                backend: .inMemory(session)
            ) == .data(Data([0x09]))
        )
    }

    @Test
    func `routes UI kit keys to ghostty for exec backends`() {
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x50,
                backend: .exec
            ) == .ghostty(GHOSTTY_KEY_ARROW_LEFT)
        )
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x04,
                backend: .exec
            ) == .ghostty(GHOSTTY_KEY_A)
        )
    }

    @Test
    func `routes modified UI kit arrow keys to ghostty for in memory backends`() {
        let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x50,
                backend: .inMemory(session),
                modifiers: .alt
            ) == .ghostty(GHOSTTY_KEY_ARROW_LEFT)
        )
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x4F,
                backend: .inMemory(session),
                modifiers: .ctrl
            ) == .ghostty(GHOSTTY_KEY_ARROW_RIGHT)
        )
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x29,
                backend: .inMemory(session),
                modifiers: .super_
            ) == .ghostty(GHOSTTY_KEY_ESCAPE)
        )
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x2B,
                backend: .inMemory(session),
                modifiers: .shift
            ) == .ghostty(GHOSTTY_KEY_TAB)
        )
        #expect(
            TerminalHardwareKeyRouter.routeUIKit(
                usage: 0x2A,
                backend: .inMemory(session),
                modifiers: .alt
            ) == .ghostty(GHOSTTY_KEY_BACKSPACE)
        )
    }

    @Test
    func `routes app kit arrow keys directly for in memory backends`() {
        let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x7B,
                backend: .inMemory(session)
            ) == .data(Data("\u{1B}[D".utf8))
        )
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x75,
                backend: .inMemory(session)
            ) == .data(Data("\u{1B}[3~".utf8))
        )
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x30,
                backend: .inMemory(session)
            ) == .data(Data([0x09]))
        )
    }

    @Test
    func `routes app kit navigation through mode aware ghostty encoding when opted in`() {
        let session = InMemoryTerminalSession(
            ghosttyEncodesNavigationKeys: true, write: { _ in }, resize: { _ in }
        )
        let keys: [(UInt16, ghostty_input_key_e)] = [
            (0x7B, GHOSTTY_KEY_ARROW_LEFT), (0x7C, GHOSTTY_KEY_ARROW_RIGHT),
            (0x7D, GHOSTTY_KEY_ARROW_DOWN), (0x7E, GHOSTTY_KEY_ARROW_UP),
            (0x73, GHOSTTY_KEY_HOME), (0x77, GHOSTTY_KEY_END),
            (0x74, GHOSTTY_KEY_PAGE_UP), (0x79, GHOSTTY_KEY_PAGE_DOWN),
            (0x75, GHOSTTY_KEY_DELETE),
        ]
        for (keyCode, key) in keys {
            #expect(
                TerminalHardwareKeyRouter.routeAppKit(
                    keyCode: keyCode, backend: .inMemory(session)
                ) == .ghostty(key)
            )
            for modifiers: TerminalInputModifiers in [[], .shift, .ctrl, .alt] {
                #expect(
                    TerminalHardwareKeyRouter.routeAppKit(
                        keyCode: keyCode, backend: .inMemory(session), modifiers: modifiers
                    ) == .ghostty(key)
                )
            }
        }
    }

    @Test
    func `preserves app kit unmodified tab and backspace direct input`() {
        let session = InMemoryTerminalSession(
            ghosttyEncodesNavigationKeys: true, write: { _ in }, resize: { _ in }
        )
        for (keyCode, byte): (UInt16, UInt8) in [(0x30, 0x09), (0x33, 0x7F)] {
            #expect(
                TerminalHardwareKeyRouter.routeAppKit(
                    keyCode: keyCode, backend: .inMemory(session)
                ) == .data(Data([byte]))
            )
        }
    }

    @Test
    func `routes public app kit hardware keys to ghostty for in memory backends`() {
        let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
        #expect(
            TerminalHardwareKeyRouter.routePublicAppKit(
                keyCode: 0x7B,
                backend: .inMemory(session),
                modifiers: []
            ) == .ghostty(GHOSTTY_KEY_ARROW_LEFT)
        )
        #expect(
            TerminalHardwareKeyRouter.routePublicAppKit(
                keyCode: 0x7E,
                backend: .inMemory(session),
                modifiers: []
            ) == .ghostty(GHOSTTY_KEY_ARROW_UP)
        )
        #expect(
            TerminalHardwareKeyRouter.routePublicAppKit(
                keyCode: 0x74,
                backend: .inMemory(session),
                modifiers: []
            ) == .ghostty(GHOSTTY_KEY_PAGE_UP)
        )
        #expect(
            TerminalHardwareKeyRouter.routePublicAppKit(
                keyCode: 0xFFFF,
                backend: .inMemory(session),
                modifiers: []
            ) == .ghostty(GHOSTTY_KEY_UNIDENTIFIED)
        )
    }

    @Test
    func `routes app kit keys to ghostty for exec backends`() {
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x7B,
                backend: .exec
            ) == .ghostty(GHOSTTY_KEY_ARROW_LEFT)
        )
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x33,
                backend: .exec
            ) == .ghostty(GHOSTTY_KEY_BACKSPACE)
        )
    }

    @Test
    func `app kit interpreted commands are replayed as key events`() {
        #expect(
            TerminalKeyEventHandler.shouldReplayInterpretedCommand(
                #selector(NSResponder.insertTab(_:))
            )
        )
        #expect(
            TerminalKeyEventHandler.shouldReplayInterpretedCommand(
                NSSelectorFromString("insertBacktab:")
            )
        )
        #expect(
            TerminalKeyEventHandler.shouldReplayInterpretedCommand(
                #selector(NSResponder.moveUp(_:))
            )
        )
    }

    @MainActor
    @Test
    func `perform key equivalent asks host policy before surface lookup`() throws {
        let previousPolicy = AppTerminalView.hostKeyEquivalentPolicy
        defer {
            AppTerminalView.hostKeyEquivalentPolicy = previousPolicy
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let view = AppTerminalView(frame: window.contentView?.bounds ?? .zero)
        window.contentView = view
        #expect(window.makeFirstResponder(view))

        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 1,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "q",
                charactersIgnoringModifiers: "q",
                isARepeat: false,
                keyCode: 0x0C
            )
        )

        var policyCallCount = 0
        AppTerminalView.hostKeyEquivalentPolicy = TerminalHostKeyEquivalentPolicy { received in
            policyCallCount += 1
            return received.keyCode == event.keyCode
        }

        #expect(!view.performKeyEquivalent(with: event))
        #expect(policyCallCount == 1)
    }

    @MainActor
    @Test
    func `key down asks host policy before terminal input`() throws {
        let previousPolicy = AppTerminalView.hostKeyEquivalentPolicy
        defer {
            AppTerminalView.hostKeyEquivalentPolicy = previousPolicy
        }

        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                characters: ",",
                charactersIgnoringModifiers: ",",
                isARepeat: false,
                keyCode: 0x2B
            )
        )

        var policyCallCount = 0
        AppTerminalView.hostKeyEquivalentPolicy = TerminalHostKeyEquivalentPolicy { received in
            policyCallCount += 1
            return received.keyCode == event.keyCode
        }

        let view = AppTerminalView(frame: .zero)
        view.keyDown(with: event)

        #expect(policyCallCount == 1)
    }

    @Test
    func `control comma keeps printable text for terminal replay`() throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                characters: ",",
                charactersIgnoringModifiers: ",",
                isARepeat: false,
                keyCode: 0x2B
            )
        )

        #expect(TerminalKeyEventHandler.shouldIncludeTextWhenReplayingInterpretedCommand(event))
    }

    @Test
    func `control letters replay through keycode and modifiers`() throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                characters: "\u{01}",
                charactersIgnoringModifiers: "a",
                isARepeat: false,
                keyCode: 0x00
            )
        )

        #expect(!TerminalKeyEventHandler.shouldIncludeTextWhenReplayingInterpretedCommand(event))
    }

    /// Quote HID 0x34 must translate to AppKit keycode 0x27, not fall
    /// through to `0` (which is AppKit's keycode for the `A` key) nor to
    /// `GHOSTTY_KEY_QUOTE.rawValue` (which happens to equal AppKit's
    /// keycode for Tab — the original bug).
    @Test
    func `app kit key code for UI kit translates quote to mac keycode`() {
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x34) == 0x27
        )
    }

    @Test
    func `app kit key code for UI kit translates common keys`() {
        // Letter A: HID 0x04 → AppKit 0x00
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x04) == 0x00
        )
        // Tab: HID 0x2B → AppKit 0x30
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x2B) == 0x30
        )
        // Enter: HID 0x28 → AppKit 0x24
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x28) == 0x24
        )
        // ArrowUp: HID 0x52 → AppKit 0x7E
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x52) == 0x7E
        )
    }

    @Test
    func `app kit key code for ghostty keys translates common keys`() {
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_A) == 0x00
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_TAB) == 0x30
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_ESCAPE) == 0x35
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_ARROW_LEFT) == 0x7B
        )
    }

    @Test
    func `app kit key code for ghostty keys translates higher function and volume keys`() {
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_F17) == 0x40
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_F18) == 0x4F
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_F19) == 0x50
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_F20) == 0x5A
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_AUDIO_VOLUME_UP) == 0x48
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_AUDIO_VOLUME_DOWN) == 0x49
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_AUDIO_VOLUME_MUTE) == 0x4A
        )
    }

    @Test
    func `app kit key code for ghostty keys returns sentinel for keys absent from mac`() {
        let sentinel = TerminalHardwareKeyRouter.unidentifiedAppKitKeyCode
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_CONTEXT_MENU) == sentinel
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_INSERT) == sentinel
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_CUT) == sentinel
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCode(for: GHOSTTY_KEY_INTL_BACKSLASH) == sentinel
        )
    }

    /// HID usages that have no AppKit counterpart must not collapse to `0`
    /// (AppKit's keycode for `A`). They must return the sentinel so
    /// libghostty's native-keycode lookup resolves them to `.unidentified`.
    @Test
    func `app kit key code for UI kit returns sentinel for keys absent from mac`() {
        let sentinel = TerminalHardwareKeyRouter.unidentifiedAppKitKeyCode
        // CUT, COPY, PASTE, CONTEXT_MENU, INSERT, PRINT_SCREEN, SCROLL_LOCK,
        // PAUSE and the higher function keys past F20 are in uiKitMap but
        // have no AppKit virtual keycode.
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x7B) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x7C) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x7D) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x65) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x49) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x46) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x47) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x48) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x70) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x71) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x72) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x73) == sentinel)
    }

    @Test
    func `app kit key code for UI kit translates divergent and higher function keys`() {
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x53) == 0x47
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x6C) == 0x40
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x6D) == 0x4F
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x6E) == 0x50
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x6F) == 0x5A
        )
    }

    @Test
    func `app kit key code for UI kit translates volume keys`() {
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x7F) == 0x4A
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x80) == 0x48
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x81) == 0x49
        )
    }

    /// The pinned Ghostty keycode table resolves the international backslash
    /// HID usage (`0x64`) to AppKit's ISO section keycode (`0x0A`).
    @Test
    func `app kit key code for UI kit translates intl backslash key`() {
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x64) == 0x0A
        )
        #expect(
            TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x32)
                == TerminalHardwareKeyRouter.unidentifiedAppKitKeyCode
        )
    }

    @Test
    func `route app kit recognizes higher function and volume keys`() {
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x40,
                backend: .exec
            ) == .ghostty(GHOSTTY_KEY_F17)
        )
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x5A,
                backend: .exec
            ) == .ghostty(GHOSTTY_KEY_F20)
        )
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x48,
                backend: .exec
            ) == .ghostty(GHOSTTY_KEY_AUDIO_VOLUME_UP)
        )
        #expect(
            TerminalHardwareKeyRouter.routeAppKit(
                keyCode: 0x4A,
                backend: .exec
            ) == .ghostty(GHOSTTY_KEY_AUDIO_VOLUME_MUTE)
        )
    }

    @Test
    func `app kit key code for UI kit returns sentinel for unknown HID`() {
        // HID usages not in uiKitMap at all.
        let sentinel = TerminalHardwareKeyRouter.unidentifiedAppKitKeyCode
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0xFFFE) == sentinel)
        #expect(TerminalHardwareKeyRouter.appKitKeyCodeForUIKit(usage: 0x0001) == sentinel)
    }

    @Test
    func `app kit direct input requires no modifiers`() {
        #expect(
            TerminalKeyEventHandler.shouldUseDirectInput(
                modifierFlags: []
            )
        )
        #expect(
            !TerminalKeyEventHandler.shouldUseDirectInput(
                modifierFlags: [.shift]
            )
        )
        #expect(
            !TerminalKeyEventHandler.shouldUseDirectInput(
                modifierFlags: [.control]
            )
        )
        #expect(
            !TerminalKeyEventHandler.shouldUseDirectInput(
                modifierFlags: [.option]
            )
        )
        #expect(
            !TerminalKeyEventHandler.shouldUseDirectInput(
                modifierFlags: [.command]
            )
        )
    }
}
