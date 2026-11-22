@testable import GhosttyTerminal
import AppKit
import Foundation
import Testing

@MainActor
struct TerminalCursorResetTests {
    @Test
    func `cursor color follows configuration and canonical overrides`() async throws {
        let output = CursorReplyBuffer()
        let session = InMemoryTerminalSession(write: { output.append($0) }, resize: { _ in })
        let controller = TerminalController(
            configSource: .generated("cursor-color = #12abef"), theme: TerminalTheme()
        )
        let view = AppTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
        view.controller = controller
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil; view.controller = nil }
        await Task.yield()

        func query(after bytes: String) async throws -> String {
            _ = output.take()
            session.receive(bytes + "\u{1b}]12;?\u{7}")
            controller.tick()
            try await Task.sleep(for: .milliseconds(100))
            return String(decoding: output.take(), as: UTF8.self)
        }
        let initial = try await query(after: "\u{1b}c\u{1b}]12;rgb:12/ab/ef\u{7}")
        #expect(initial.contains("1212/abab/efef"))
        #expect(controller.updateConfigSource(.generated("cursor-color = #fedcba")))
        let reloaded = try await query(after: "\u{1b}]12;rgb:fe/dc/ba\u{7}")
        #expect(reloaded.contains("fefe/dcdc/baba"))
        #expect(controller.updateConfigSource(.generated("foreground = #abcdef\ncursor-color = cell-foreground")))
        let dynamic = try await query(after: "\u{1b}]112\u{7}")
        #expect(dynamic.contains("abab/cdcd/efef"))
        let overridden = try await query(after: "\u{1b}c\u{1b}]12;rgb:11/22/33\u{7}")
        #expect(overridden.contains("1111/2222/3333"))
        let reset = try await query(after: "\u{1b}]112\u{7}")
        #expect(reset.contains("abab/cdcd/efef"))
    }

    @Test
    func `snapshot restores cursor shape after native reset`() async throws {
        let output = CursorReplyBuffer()
        let session = InMemoryTerminalSession(write: { output.append($0) }, resize: { _ in })
        let controller = TerminalController(
            configSource: .generatedSandwich(
                preRecursive: "cursor-style = bar\ncursor-style-blink = true",
                postRecursive: ""
            ), theme: TerminalTheme()
        )
        #expect(controller.resolvedAppearance?.cursorStyle == "bar")
        let view = AppTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
        view.controller = controller
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil; view.controller = nil }
        await Task.yield()
        session.receive("\u{1b}P$q q\u{1b}\\")
        controller.tick()
        try await Task.sleep(for: .milliseconds(100))
        let before = output.take()
        // RIS resets the native parser cursor to block. Server snapshots must restore DECSCUSR.
        session.receive("\u{1b}c\u{1b}[5 q\u{1b}P$q q\u{1b}\\")
        controller.tick()
        try await Task.sleep(for: .milliseconds(100))
        let after = output.take()
        #expect(String(decoding: before, as: UTF8.self).contains("5 q"))
        #expect(String(decoding: after, as: UTF8.self).contains("5 q"))
        // A full-screen app's explicit steady block must also win over configured bar.
        session.receive("\u{1b}c\u{1b}[2 q\u{1b}P$q q\u{1b}\\")
        controller.tick()
        try await Task.sleep(for: .milliseconds(100))
        #expect(String(decoding: output.take(), as: UTF8.self).contains("2 q"))
    }
}

private final class CursorReplyBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ value: Data) { lock.lock(); data.append(value); lock.unlock() }
    func take() -> Data { lock.lock(); defer { lock.unlock() }; let value = data; data.removeAll(); return value }
}
