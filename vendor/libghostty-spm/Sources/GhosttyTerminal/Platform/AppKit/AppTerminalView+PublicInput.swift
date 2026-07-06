//
//  AppTerminalView+PublicInput.swift
//  libghostty-spm
//
//  Public wrappers around `TerminalSurface` write paths so hosts can
//  inject bytes into the pty without reaching for internal API.
//

#if canImport(AppKit) && !canImport(UIKit)
    import AppKit
    import GhosttyKit

    extension AppTerminalView {
        /// Send raw UTF-8 text directly to the underlying pty (bypassing
        /// key translation). Use this for synthetic input like `\x1b[Z`
        /// (Shift+Tab / CSI Z) or multi-line paste-style injections.
        /// No-op when the surface has not been created yet.
        public func sendText(_ text: String) {
            surface?.sendText(text)
        }

        /// Invoke a named Ghostty binding action (e.g. "copy_to_clipboard",
        /// "clear_screen"). Returns true when the action dispatched.
        @discardableResult
        public func performBindingAction(_ action: String) -> Bool {
            surface?.performBindingAction(action) ?? false
        }

        @discardableResult
        public func sendHardwareKey(
            keyCode: UInt16,
            modifiers: TerminalInputModifiers = [],
            text: String? = nil,
            unshiftedCodepoint: UInt32? = nil
        ) -> Bool {
            guard let surface else { return false }

            switch TerminalHardwareKeyRouter.routePublicAppKit(
                keyCode: keyCode,
                backend: configuration.backend,
                modifiers: modifiers
            ) {
            case .data:
                return false
            case let .ghostty(ghosttyKey):
                guard ghosttyKey != GHOSTTY_KEY_UNIDENTIFIED else {
                    return false
                }
                var input = keyInput(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    unshiftedCodepoint: unshiftedCodepoint
                )
                if let text, !text.isEmpty {
                    return text.withCString { ptr in
                        input.text = ptr
                        return surface.sendKeyEvent(input)
                    }
                }
                return surface.sendKeyEvent(input)
            }
        }

        private func keyInput(
            keyCode: UInt16,
            modifiers: TerminalInputModifiers,
            unshiftedCodepoint: UInt32?
        ) -> ghostty_input_key_s {
            var input = ghostty_input_key_s()
            input.action = GHOSTTY_ACTION_PRESS
            input.keycode = UInt32(keyCode)
            input.mods = modifiers.ghosttyMods
            input.text = nil
            input.composing = false
            if let unshiftedCodepoint {
                input.unshifted_codepoint = unshiftedCodepoint
            }

            var consumedModifiers = modifiers
            consumedModifiers.remove(.ctrl)
            consumedModifiers.remove(.super_)
            input.consumed_mods = consumedModifiers.ghosttyMods
            return input
        }
    }
#endif
