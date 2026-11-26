import AppKit
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class UploadPickerViewTests: XCTestCase {
  func testUploadMoreKeepsScrolledTreeVisibleDuringAndAfterRefresh() async throws {
    let names =
      (0..<120).map { "file-\($0)" }
      + (0..<35).map { ".hidden-\($0)" }
      + ["build", "dist", "vendor", "target", "node_modules"]
    let entries = names.map {
      UploadPickerEntry(path: "/local/" + $0, name: $0, isDirectory: false, size: 12)
    }
    let listing = UploadPickerDelayedListing(entries: entries)
    let model = UploadPickerModel(
      originWindowID: nil, endpoints: CopyPickerEndpoints([
        .init(id: .local, label: "This Mac"), .init(id: .remote("test"), label: "Test"),
      ]), home: { _, _ in "/remote" },
      list: { _, endpoint, _ in endpoint == .local ? await listing.list() : [] },
      transfer: { file, destination, _, _, _, _ in
        SSHFileUploadResult(
          outcome: .skipped, basename: file.name, path: destination + "/" + file.name, bytes: 0)
      })
    model.source.root = "/local"
    model.source.filters = FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true)
    model.source.children["/local"] = entries
    model.target.endpoint = .remote(PaneContentID("test"))
    model.target.folder = "/remote"
    model.target.root = "/remote"
    model.target.filters = FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true)
    model.target.children["/remote"] = entries.map {
      UploadPickerEntry(
        path: "/remote/" + $0.name, name: $0.name, isDirectory: false, size: $0.size)
    }
    model.selected = [entries[0].path: entries[0]]
    let host = NSHostingView(rootView: UploadPickerView(model: model))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    try await settle(host)
    if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let image = NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: host.bounds.size)
      let attachment = XCTAttachment(image: image)
      attachment.name = "Copy files full modal"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    let scrolls = descendants(host).compactMap { $0 as? NSScrollView }
    let scroll = try XCTUnwrap(
      scrolls.first {
        host.convert($0.bounds, from: $0).midX < host.bounds.midX
      })
    let document = try XCTUnwrap(scroll.documentView)
    scroll.contentView.scroll(
      to: NSPoint(x: 0, y: document.frame.height - scroll.contentSize.height - 40))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await settle(host)
    XCTAssertGreaterThan(scroll.contentView.bounds.minY, 1000)
    let initialHeight = document.frame.height
    assertRowsRendered(in: scroll, name: "before")
    model.upload()
    for _ in 0..<1000 where model.running { await Task.yield() }
    XCTAssertFalse(model.results.isEmpty)
    try await settle(host)
    await listing.delayNext()
    let reset = Task { await model.uploadMore() }
    for _ in 0..<1000 {
      if await listing.waiting { break }
      await Task.yield()
    }
    let waiting = await listing.waiting
    XCTAssertTrue(waiting)
    try await settle(host)
    assertRowsRendered(in: scroll, name: "refreshing")
    XCTAssertEqual(model.source.children["/local"]?.count, entries.count)
    XCTAssertGreaterThan(document.frame.height, scroll.contentSize.height)
    XCTAssertFalse(document.visibleRect.isEmpty)
    await listing.resume()
    await reset.value
    try await settle(host)
    XCTAssertEqual(model.source.children["/local"]?.count, entries.count)
    XCTAssertFalse(document.visibleRect.isEmpty)
    XCTAssertLessThan(scroll.contentView.bounds.minY, document.frame.maxY)
    XCTAssertEqual(document.frame.height, initialHeight, accuracy: 2)
    assertRowsRendered(in: scroll, name: "after")
    model.source.filters = FileTreeFilters()
    try await settle(host)
    XCTAssertEqual(model.source.visible("/local").count, 120)
    assertRowsRendered(in: scroll, name: "filtered")
    let remoteScroll = try XCTUnwrap(
      scrolls.first {
        host.convert($0.bounds, from: $0).midX > host.bounds.midX
      })
    let remoteDocument = try XCTUnwrap(remoteScroll.documentView)
    remoteScroll.contentView.scroll(
      to: NSPoint(
        x: 0, y: remoteDocument.frame.height - remoteScroll.contentSize.height - 40))
    remoteScroll.reflectScrolledClipView(remoteScroll.contentView)
    try await settle(host)
    XCTAssertGreaterThan(remoteScroll.contentView.bounds.minY, 1000)
    model.target.filters = FileTreeFilters()
    try await settle(host)
    XCTAssertEqual(model.target.visible("/remote").count, 120)
    assertRowsRendered(in: remoteScroll, name: "remote-filtered")
    XCTAssertEqual(
      host.convert(scroll.bounds, from: scroll).minY,
      host.convert(remoteScroll.bounds, from: remoteScroll).minY, accuracy: 1)
    XCTAssertEqual(scroll.bounds.height, remoteScroll.bounds.height, accuracy: 1)
  }

  private func assertRowsRendered(
    in scroll: NSScrollView, name: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let bounds = scroll.bounds
    guard !bounds.isEmpty, let bitmap = scroll.bitmapImageRepForCachingDisplay(in: bounds) else {
      XCTFail("Could not capture the picker viewport", file: file, line: line)
      return
    }
    scroll.cacheDisplay(in: bounds, to: bitmap)
    let attachment = XCTAttachment(
      image: NSImage(cgImage: bitmap.cgImage!, size: bounds.size))
    attachment.name = "Upload viewport " + name
    attachment.lifetime = .keepAlways
    add(attachment)

    // Rows are 26 points tall with a 1-point gap. Check for glyphs throughout the viewport.
    let bandHeight = max(1, Int((27 * CGFloat(bitmap.pixelsHigh) / bounds.height).rounded()))
    let bands = Array(stride(from: 0, to: bitmap.pixelsHigh, by: bandHeight))
    let renderedBands = bands.filter { top in
      (top..<min(top + bandHeight, bitmap.pixelsHigh)).contains { y in
        // The leading half includes filenames and excludes the scrollbar.
        (0..<(bitmap.pixelsWide / 2)).contains { x in
          guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
            return false
          }
          // Secondary and disabled rows can render at half opacity before antialiasing.
          return color.alphaComponent >= 0.25
            && max(color.redComponent, color.greenComponent, color.blueComponent) > 0.4
        }
      }
    }
    XCTAssertGreaterThan(
      renderedBands.count, bands.count / 2, "Missing rendered rows in \(name)",
      file: file, line: line)
  }

  private func descendants(_ view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants($0) }
  }
  private func settle(_ host: NSView) async throws {
    try await Task.sleep(for: .milliseconds(150))
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
  }
}

private actor UploadPickerDelayedListing {
  let entries: [UploadPickerEntry]
  var delayed = false
  var continuation: CheckedContinuation<Void, Never>?
  var waiting: Bool { continuation != nil }
  init(entries: [UploadPickerEntry]) { self.entries = entries }
  func delayNext() { delayed = true }
  func list() async -> [UploadPickerEntry] {
    if delayed { await withCheckedContinuation { continuation = $0 } }
    return entries
  }
  func resume() {
    delayed = false
    continuation?.resume()
    continuation = nil
  }
}
