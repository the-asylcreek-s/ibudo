import AppKit

@MainActor
public enum FocusResponderAdapter {
  static func paletteEditor(in window: NSWindow?) -> NSTextView? {
    guard let window, let editor = window.firstResponder as? NSTextView,
      editor.isFieldEditor,
      let field = fieldEditorOwner(for: editor, in: window) as? CommandPaletteFocusableNSTextField,
      field.isFocusActive, field.window === window, field.currentEditor() === editor
    else { return nil }
    return editor
  }

  static func isNativeTextInput(_ responder: NSResponder?) -> Bool {
    guard responder is NSTextInputClient else {
      return false
    }
    if isPaneOwnedTextInput(responder) {
      return false
    }
    if responder is ComposerOwnedTextInputResponder {
      return false
    }
    return responder.map { String(describing: type(of: $0)) } != "IbudoGhosttyTerminalView"
  }

  static func isPaneOwnedTextInput(_ responder: NSResponder?) -> Bool {
    guard let responder else {
      return false
    }
    if responder is PaneOwnedTextInputResponder || responder is BrowserOwnedTextInputResponder {
      return true
    }
    if let responderView = responder as? NSView {
      var ancestor = responderView.superview
      while let view = ancestor {
        if view is PaneOwnedTextInputResponder || view is BrowserOwnedTextInputResponder {
          return true
        }
        ancestor = view.superview
      }
    }
    guard
      let fieldEditor = responder as? NSTextView,
      fieldEditor.isFieldEditor
    else {
      return false
    }
    return fieldEditor.delegate is PaneOwnedTextInputResponder
      || fieldEditor.delegate is BrowserOwnedTextInputResponder
  }

  public static func isInPanel(_ responder: NSResponder?) -> Bool {
    var view = responder as? NSView
    if let editor = responder as? NSTextView, editor.isFieldEditor {
      view = editor.delegate as? NSView ?? view
    }
    return sequence(first: view, next: { $0?.superview }).prefix { $0 != nil }
      .contains { $0 is PanelKeyboardHost }
  }

  public static func isComposerTextInput(_ responder: NSResponder?) -> Bool {
    responder is ComposerOwnedTextInputResponder
  }

  static func textInputRestoreTarget(
    for responder: NSResponder?,
    in window: NSWindow?
  ) -> NSResponder? {
    guard
      let responder,
      let fieldEditor = responder as? NSTextView,
      fieldEditor.isFieldEditor
    else {
      return responder
    }
    return fieldEditorOwner(for: fieldEditor, in: window) ?? responder
  }

  private static func fieldEditorOwner(
    for fieldEditor: NSTextView,
    in window: NSWindow?
  ) -> NSResponder? {
    if let control = fieldEditor.delegate as? NSControl,
      control.window === window
    {
      return control
    }
    return control(in: window?.contentView, owning: fieldEditor)
  }

  private static func control(in view: NSView?, owning fieldEditor: NSTextView) -> NSControl? {
    guard let view else {
      return nil
    }
    if let control = view as? NSControl,
      control.currentEditor() === fieldEditor
    {
      return control
    }
    for subview in view.subviews {
      if let control = control(in: subview, owning: fieldEditor) {
        return control
      }
    }
    return nil
  }

  static func window(containing responder: NSResponder) -> NSWindow? {
    if let view = responder as? NSView {
      return view.window
    }
    if let window = responder as? NSWindow {
      return window
    }
    return nil
  }

  static func windowID(for window: NSWindow?) -> String? {
    window.map { String($0.windowNumber) }
  }

  static func windowHasModalSurface(_ window: NSWindow?) -> Bool {
    guard let window else {
      return false
    }
    return window.attachedSheet != nil || window.sheetParent != nil
  }
}
