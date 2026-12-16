import AppKit
import IbudoCore

@MainActor
final class BrowserAddressFieldFocusRegistry {
  enum EndpointStatus {
    case missing
    case installed
    case stale
  }

  enum FocusResult {
    case focused
    case missing
    case stale
    case rejected
  }

  private final class Entry {
    weak var field: NSTextField?
    let generation: Int

    init(field: NSTextField, generation: Int) {
      self.field = field
      self.generation = generation
    }
  }

  var focusRealized: (@MainActor (PaneContentID, String) -> Void)?
  private var entries: [PaneContentID: Entry] = [:]
  private var generations: [PaneContentID: Int] = [:]
  private weak var mainWindow: NSWindow?
  // A new empty pane is focused before its address field is installed; replay once it attaches.
  private var pendingFocus: (paneID: PaneContentID, intendedWindowID: String?)?

  func bindMainWindow(_ window: NSWindow) {
    mainWindow = window
  }

  func register(_ field: NSTextField, for paneID: PaneContentID) -> Int {
    let generation = (generations[paneID] ?? 0) + 1
    generations[paneID] = generation
    entries[paneID] = Entry(field: field, generation: generation)
    return generation
  }

  func unregister(paneID: PaneContentID, generation: Int) {
    guard entries[paneID]?.generation == generation else { return }
    entries[paneID] = nil
    if pendingFocus?.paneID == paneID { pendingFocus = nil }
  }

  func fieldDidAttachToWindow(paneID: PaneContentID) {
    guard let pending = pendingFocus, pending.paneID == paneID else { return }
    pendingFocus = nil
    _ = focus(paneID: paneID, intendedWindowID: pending.intendedWindowID)
  }

  func cancelPendingFocus() {
    pendingFocus = nil
  }

  func status(for paneID: PaneContentID) -> EndpointStatus {
    guard generations[paneID] != nil else { return .missing }
    guard let field = entries[paneID]?.field, field.window != nil else { return .stale }
    return .installed
  }

  func status(for paneID: PaneContentID, intendedWindowID: String?) -> EndpointStatus {
    guard generations[paneID] != nil else { return .missing }
    guard let field = entries[paneID]?.field, let window = field.window,
      matches(window, intendedWindowID: intendedWindowID)
    else {
      return .stale
    }
    return .installed
  }

  func windowID(for paneID: PaneContentID) -> String? {
    guard let window = entries[paneID]?.field?.window else { return nil }
    return String(window.windowNumber)
  }

  func isFocusRealized(paneID: PaneContentID, intendedWindowID: String?) -> Bool {
    guard let field = entries[paneID]?.field, let window = field.window,
      matches(window, intendedWindowID: intendedWindowID)
    else { return false }
    return window.firstResponder === field
      || field.currentEditor() === window.firstResponder && window.firstResponder != nil
  }

  func focus(paneID: PaneContentID, intendedWindowID: String?) -> FocusResult {
    pendingFocus = nil
    guard generations[paneID] != nil, let entry = entries[paneID], let field = entry.field,
      let window = field.window
    else {
      pendingFocus = (paneID, intendedWindowID)
      return generations[paneID] == nil ? .missing : .stale
    }
    // Like terminal focus, no intended window means the window the field is in. Openers that
    // focus a new pane by tab, such as New Browser Pane, carry no window ID.
    guard intendedWindowID == nil || matches(window, intendedWindowID: intendedWindowID) else {
      return .stale
    }
    let accepted = window.firstResponder === field || window.makeFirstResponder(field)
    guard accepted, represents(field, responder: window.firstResponder) else {
      return .rejected
    }
    if let editor = field.currentEditor() {
      editor.selectAll(nil)
    } else {
      field.selectText(nil)
    }
    focusRealized?(paneID, String(window.windowNumber))
    return .focused
  }

  func matches(_ window: NSWindow?, intendedWindowID: String?) -> Bool {
    guard let window else { return false }
    return matches(window, intendedWindowID: intendedWindowID)
  }

  private func matches(_ window: NSWindow, intendedWindowID: String?) -> Bool {
    guard let intendedWindowID else { return false }
    if intendedWindowID == "main-window" {
      return window === mainWindow
    }
    return intendedWindowID == String(window.windowNumber)
  }

  private func represents(_ field: NSTextField, responder: NSResponder?) -> Bool {
    if responder === field { return true }
    guard let editor = responder as? NSTextView, editor.isFieldEditor else { return false }
    return editor.delegate === field
  }
}
