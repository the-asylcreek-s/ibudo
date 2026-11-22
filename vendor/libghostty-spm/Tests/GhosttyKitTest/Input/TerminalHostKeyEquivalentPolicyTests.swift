#if canImport(AppKit) && !canImport(UIKit)
    import AppKit
    @testable import GhosttyTerminal
    import Testing

    /// Ibudo: the host gets first refusal on key equivalents before the terminal.
    struct TerminalHostKeyEquivalentPolicyTests {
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
    }
#endif
