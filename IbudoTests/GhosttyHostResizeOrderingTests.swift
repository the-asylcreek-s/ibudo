import AppKit
import Foundation
import GhosttyKit
import XCTest

@testable import GhosttyTerminal

@MainActor
final class GhosttyHostResizeOrderingTests: XCTestCase {
  func testHostedViewCanKeepAnExactGridInSmallerAndLargerPanes() throws {
    _ = NSApplication.shared
    let bounds = NSRect(x: 0, y: 0, width: 800, height: 500)
    let pane = NSView(frame: bounds)
    pane.clipsToBounds = true
    let window = NSWindow(
      contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = pane
    let controller = TerminalController(configSource: .generated("""
      window-padding-x = 7,3
      window-padding-y = 11,4
      window-padding-balance = true
      """))
    let probe = HostResizeQueryProbe()
    let session = InMemoryTerminalSession(
      write: { probe.receive($0) }, resize: { probe.resize($0) })
    probe.session = session
    let view = AppTerminalView(frame: bounds)
    view.configuration = .init(backend: .inMemory(session))
    view.controller = controller
    pane.addSubview(view)
    defer {
      view.releaseSurface()
      window.close()
    }
    let surface = try XCTUnwrap(view.surface)
    let target = try XCTUnwrap(view.viewSize(forColumns: 73, rows: 19))
    settle()
    probe.reset()

    func applyGrid(_ phase: String) throws {
      let target = try XCTUnwrap(view.viewSize(forColumns: 73, rows: 19))
      view.frame = NSRect(origin: CGPoint(x: 0, y: pane.bounds.maxY - target.height), size: target)
      view.fitToSize()
      let grid = try XCTUnwrap(surface.size())
      XCTAssertEqual(grid.columns, 73, phase)
      XCTAssertEqual(grid.rows, 19, phase)
      XCTAssertEqual(view.frame.maxY, pane.bounds.maxY)
      XCTAssertEqual(view.gridMetrics(forViewSize: target), grid)
    }
    for factor in [0.5, 1.5] {
      pane.setFrameSize(NSSize(width: target.width * factor, height: target.height * factor))
      try applyGrid("Pane size factor \(factor)")
    }
    XCTAssertTrue(surface.performBindingAction("increase_font_size:2"))
    try applyGrid("Font size change")
    let alternateScale: CGFloat = window.backingScaleFactor == 2 ? 1 : 2
    view.core.scaleFactor = { alternateScale }
    view.fitToSize()
    try applyGrid("Backing scale change")
    settle()
    XCTAssertEqual(probe.viewports.last?.columns, 73)
    XCTAssertEqual(probe.viewports.last?.rows, 19)
    assertReplies(probe, phase: "fixed grid")
  }

  func testSizeQueriesMatchPublishedHostResizeAcrossLayoutChanges() throws {
    _ = NSApplication.shared
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    let window = NSWindow(
      contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    let probe = HostResizeQueryProbe()
    let session = InMemoryTerminalSession(
      write: { probe.receive($0) }, resize: { probe.resize($0) })
    probe.session = session
    let controller = TerminalController()
    let coordinator = TerminalSurfaceCoordinator()
    let delegate = HostResizeGridDelegate()
    coordinator.delegate = delegate
    var scale = 1.0
    coordinator.isAttached = { view.window != nil }
    coordinator.viewSize = { (view.frame.width, view.frame.height) }
    coordinator.scaleFactor = { scale }
    coordinator.platformSetup = { config in
      config.platform_tag = GHOSTTY_PLATFORM_MACOS
      config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(
        nsview: Unmanaged.passUnretained(view).toOpaque()))
    }
    coordinator.configuration = .init(backend: .inMemory(session))
    coordinator.controller = controller
    defer {
      coordinator.freeSurface()
      window.close()
    }
    _ = try XCTUnwrap(coordinator.surface)
    settle(for: probe)
    XCTAssertFalse(probe.viewports.isEmpty, "Initial attachment must publish a viewport")
    XCTAssertEqual(delegate.sizes.last?.columns, coordinator.surface?.size()?.columns)
    assertReplies(probe, phase: "initial attachment")

    for width in [650.0, 1100, 650, 900] {
      probe.reset()
      view.setFrameSize(NSSize(width: width, height: 600))
      coordinator.synchronizeMetrics()
      settle(for: probe)
      assertReplies(probe, phase: "width \(width)")
      XCTAssertEqual(delegate.sizes.last?.columns, probe.viewports.last?.columns)
      XCTAssertEqual(delegate.sizes.last?.rows, probe.viewports.last?.rows)
    }

    probe.reset()
    for width in [1000.0, 550, 1150, 700] {
      view.setFrameSize(NSSize(width: width, height: 600))
      coordinator.synchronizeMetrics()
    }
    settle(for: probe)
    assertReplies(probe, phase: "resize burst")
    let finalGrid = try XCTUnwrap(coordinator.surface?.size())
    XCTAssertEqual(probe.viewports.last?.columns, finalGrid.columns)
    XCTAssertEqual(probe.viewports.last?.rows, finalGrid.rows)

    probe.reset()
    scale = 2
    coordinator.synchronizeMetrics()
    settle(for: probe)
    assertReplies(probe, phase: "backing scale change")

    probe.reset()
    XCTAssertTrue(coordinator.surface?.performBindingAction("increase_font_size:2") == true)
    settle(for: probe)
    assertReplies(probe, phase: "font size change")
    XCTAssertEqual(delegate.sizes.last?.columns, probe.viewports.last?.columns)
    XCTAssertEqual(delegate.sizes.last?.cellWidthPixels, probe.viewports.last?.cellWidthPixels)
    XCTAssertEqual(delegate.sizes.last?.cellHeightPixels, probe.viewports.last?.cellHeightPixels)

    probe.reset()
    view.setFrameSize(.zero)
    coordinator.synchronizeMetrics()
    settle()
    XCTAssertTrue(probe.viewports.isEmpty, "Zero-sized views must not resize the remote terminal")
  }

  private func settle(for probe: HostResizeQueryProbe) {
    let deadline = Date().addingTimeInterval(0.3)
    while Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.002))
      let state = probe.snapshot()
      if state.replyCount > 0 && state.pendingCount == 0 {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        return
      }
    }
  }

  private func settle() {
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
  }

  private func assertReplies(_ probe: HostResizeQueryProbe, phase: String) {
    let state = probe.snapshot()
    XCTAssertGreaterThan(state.replyCount, 0, "\(phase): no terminal size response")
    XCTAssertTrue(state.mismatches.isEmpty, "\(phase): \(state.mismatches)")
    XCTAssertEqual(state.pendingCount, 0, "\(phase): unanswered size query")
  }
}

private final class HostResizeQueryProbe: @unchecked Sendable {
  weak var session: InMemoryTerminalSession?
  private let lock = NSLock()
  private var received = Data()
  private var published: [InMemoryTerminalViewport] = []
  private struct Query {
    let viewport: InMemoryTerminalViewport
    var receivedCharacters = false
  }
  private var pending: [Query] = []
  private var mismatches: [String] = []
  private var replyCount = 0

  var viewports: [InMemoryTerminalViewport] { lock.withLock { published } }

  func resize(_ viewport: InMemoryTerminalViewport) {
    guard let session else { return }
    lock.withLock { published.append(viewport) }
    guard session.currentSurface != nil else { return }
    lock.withLock { pending.append(Query(viewport: viewport)) }
    // Mirrors tmux's response to a PTY resize with unavailable pixel dimensions.
    // Query immediately: delaying it would hide publication before Ghostty's resize.
    session.receive("\u{1b}[18t\u{1b}[14t")
  }

  func receive(_ bytes: Data) {
    lock.withLock {
      received.append(bytes)
      while let end = received.firstIndex(of: UInt8(ascii: "t")) {
        let response = String(decoding: received[...end], as: UTF8.self)
        received.removeSubrange(...end)
        guard let query = pending.first else { continue }
        let expected = query.viewport
        let values = response.dropFirst(4).dropLast().split(separator: ";").compactMap { UInt32($0) }
        if response.hasPrefix("\u{1b}[8;") {
          if values != [UInt32(expected.rows), UInt32(expected.columns)] {
            mismatches.append("published=\(expected.columns)x\(expected.rows) reply=\(values)")
          }
          pending[0].receivedCharacters = true
        } else if response.hasPrefix("\u{1b}[4;") {
          let pixels = [
            expected.cellHeightPixels == 0 ? expected.heightPixels : UInt32(expected.rows) * expected.cellHeightPixels,
            expected.cellWidthPixels == 0 ? expected.widthPixels : UInt32(expected.columns) * expected.cellWidthPixels,
          ]
          if values != pixels {
            mismatches.append("expected pixels=\(pixels) reply=\(values)")
          }
          if !query.receivedCharacters { mismatches.append("Missing character size response") }
          pending.removeFirst()
          replyCount += 1
        }
      }
    }
  }

  func reset() {
    lock.withLock {
      received.removeAll()
      published.removeAll()
      pending.removeAll()
      mismatches.removeAll()
      replyCount = 0
    }
  }

  func snapshot() -> (replyCount: Int, pendingCount: Int, mismatches: [String]) {
    lock.withLock { (replyCount, pending.count, mismatches) }
  }
}

@MainActor
private final class HostResizeGridDelegate: TerminalSurfaceGridResizeDelegate {
  var sizes: [TerminalGridMetrics] = []
  func terminalDidResize(_ size: TerminalGridMetrics) { sizes.append(size) }
}
