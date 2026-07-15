import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import SwiftUI
import XCTest

@testable import IbudoAppShell

extension CommandPaletteOverlayTests {
  func testSearchFieldCoordinatorHandlesFieldEditorCommands() {
    var submitted = false
    var escaped = false
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: { submitted = true },
      onEscape: { escaped = true },
      onNavigation: { intents.append($0) },
      onActions: {}
    )

    let coordinator = field.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()

    XCTAssertTrue(
      coordinator.responds(
        to: #selector(CommandPaletteSearchField.Coordinator.control(_:textView:doCommandBy:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveUp(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveDown(_:))))
    XCTAssertFalse(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.insertTab(_:))))

    XCTAssertTrue(escaped)
    XCTAssertTrue(submitted)
    XCTAssertEqual(intents.map(navigationIntentName), ["previous", "next"])
  }

  func testSearchFieldSubclassLeavesPaletteNavigationToFieldEditor() throws {
    var submitted = false
    var escaped = false
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteNSTextField()
    field.onSubmit = { submitted = true }
    field.onEscape = { escaped = true }
    field.onNavigation = { intents.append($0) }

    field.keyDown(with: try keyDown(characters: "\u{F700}", keyCode: 126))
    field.keyDown(with: try keyDown(characters: "\r", keyCode: 36))
    field.keyDown(with: try keyDown(characters: "\u{1b}", keyCode: 53))

    XCTAssertFalse(submitted)
    XCTAssertFalse(escaped)
    XCTAssertEqual(intents.map(navigationIntentName), [])
  }

  func testSearchFieldTextChangeUsesCallbackAsSingleMutationPath() {
    var bindingValue = ""
    var bindingSetCount = 0
    var changedValues: [String] = []
    let field = CommandPaletteSearchField(
      text: Binding(
        get: { bindingValue },
        set: { value in
          bindingSetCount += 1
          bindingValue = value
        }),
      onTextChange: { changedValues.append($0) },
      onSubmit: {},
      onEscape: {},
      onNavigation: { _ in },
      onActions: {}
    )
    let coordinator = field.makeCoordinator()
    let textField = NSTextField()
    textField.stringValue = "copy"

    coordinator.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: textField)
    )

    XCTAssertEqual(bindingSetCount, 0)
    XCTAssertEqual(changedValues, ["copy"])
  }

  func testActionListSearchFieldCoordinatorHandlesChildFieldEditorCommands() {
    var submitted = false
    var escaped = false
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteActionListSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: { submitted = true },
      onEscape: { escaped = true },
      onNavigation: { intents.append($0) }
    )

    let coordinator = field.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()

    XCTAssertTrue(
      coordinator.responds(
        to: #selector(
          CommandPaletteActionListSearchField.Coordinator.control(_:textView:doCommandBy:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveUp(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveDown(_:))))
    XCTAssertFalse(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.insertTab(_:))))

    XCTAssertTrue(escaped)
    XCTAssertTrue(submitted)
    XCTAssertEqual(intents.map(navigationIntentName), ["previous", "next"])
  }

  func testActionListSearchFieldCoordinatorHandlesModifiedArrowCurrentEvents() throws {
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteActionListSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onNavigation: { intents.append($0) }
    )

    let coordinator = field.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()
    coordinator.currentEvent = {
      try? self.keyDown(
        characters: "\u{F700}",
        modifierFlags: [.option],
        keyCode: 126
      )
    }

    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveToBeginningOfParagraph(_:))))

    coordinator.currentEvent = {
      try? self.keyDown(
        characters: "\u{F701}",
        modifierFlags: [.command],
        keyCode: 125
      )
    }

    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveToEndOfDocument(_:))))

    XCTAssertEqual(intents.map(navigationIntentName), ["pageUp", "last"])
  }

  func testSearchFieldCoordinatorHandlesModifiedArrowCurrentEvents() throws {
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onNavigation: { intents.append($0) },
      onActions: {}
    )
    let coordinator = field.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()

    coordinator.currentEvent = {
      try? self.keyDown(
        characters: "\u{F700}",
        modifierFlags: [.command],
        keyCode: 126
      )
    }
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveToBeginningOfDocument(_:))))

    coordinator.currentEvent = {
      try? self.keyDown(
        characters: "\u{F701}",
        modifierFlags: [.option],
        keyCode: 125
      )
    }
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.pageDown(_:))))

    XCTAssertEqual(intents.map(navigationIntentName), ["first", "pageDown"])
  }

  func testBothSearchFieldCoordinatorsHandlePhysicalArrowEvents() throws {
    var mainIntents: [CommandPaletteNavigationIntent] = []
    var childIntents: [CommandPaletteNavigationIntent] = []
    let mainField = CommandPaletteSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onNavigation: { mainIntents.append($0) },
      onActions: {}
    )
    let childField = CommandPaletteActionListSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onNavigation: { childIntents.append($0) }
    )
    let mainCoordinator = mainField.makeCoordinator()
    let childCoordinator = childField.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()
    let cases: [(String, NSEvent.ModifierFlags, Selector)] = [
      ("\u{F700}", [.function, .numericPad], #selector(NSResponder.moveUp(_:))),
      ("\u{F701}", [.function, .numericPad], #selector(NSResponder.moveDown(_:))),
      ("\u{F700}", [.function, .numericPad, .option], #selector(NSResponder.moveUp(_:))),
      ("\u{F701}", [.function, .numericPad, .option], #selector(NSResponder.moveDown(_:))),
      ("\u{F700}", [.function, .numericPad, .command], #selector(NSResponder.moveUp(_:))),
      ("\u{F701}", [.function, .numericPad, .command], #selector(NSResponder.moveDown(_:))),
    ]

    for (characters, modifiers, selector) in cases {
      let event = try keyDown(
        characters: characters,
        modifierFlags: modifiers,
        keyCode: characters == "\u{F700}" ? 126 : 125
      )
      mainCoordinator.currentEvent = { event }
      childCoordinator.currentEvent = { event }
      XCTAssertTrue(mainCoordinator.control(control, textView: textView, doCommandBy: selector))
      XCTAssertTrue(childCoordinator.control(control, textView: textView, doCommandBy: selector))
    }

    XCTAssertEqual(
      mainIntents.map(navigationIntentName),
      ["previous", "next", "pageUp", "pageDown", "first", "last"]
    )
    XCTAssertEqual(
      childIntents.map(navigationIntentName),
      ["previous", "next", "pageUp", "pageDown", "first", "last"]
    )
  }

  func testBothSearchFieldCoordinatorsRejectMixedModifiersAndFnPageSelectors() throws {
    let mainField = CommandPaletteSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onNavigation: { _ in XCTFail("unexpected main navigation") },
      onActions: {}
    )
    let childField = CommandPaletteActionListSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onNavigation: { _ in XCTFail("unexpected child navigation") }
    )
    let mainCoordinator = mainField.makeCoordinator()
    let childCoordinator = childField.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()
    let rejectedModifiers: [NSEvent.ModifierFlags] = [
      [.command, .option],
      [.shift, .option],
      [.control, .option],
      [.shift, .command],
    ]

    for modifiers in rejectedModifiers {
      let event = try keyDown(
        characters: "\u{F700}",
        modifierFlags: modifiers,
        keyCode: 126
      )
      mainCoordinator.currentEvent = { event }
      childCoordinator.currentEvent = { event }
      XCTAssertFalse(
        mainCoordinator.control(
          control,
          textView: textView,
          doCommandBy: #selector(NSResponder.moveUp(_:))))
      XCTAssertFalse(
        childCoordinator.control(
          control,
          textView: textView,
          doCommandBy: #selector(NSResponder.moveUp(_:))))
    }

    let fnPageEvents: [(NSEvent, Selector)] = try [
      (
        keyDown(
          characters: "\u{F72C}",
          modifierFlags: [.function, .numericPad],
          keyCode: 116
        ),
        #selector(NSResponder.pageUp(_:))
      ),
      (
        keyDown(
          characters: "\u{F72D}",
          modifierFlags: [.function, .numericPad],
          keyCode: 121
        ),
        #selector(NSResponder.pageDown(_:))
      ),
    ]
    for (event, selector) in fnPageEvents {
      mainCoordinator.currentEvent = { event }
      childCoordinator.currentEvent = { event }
      XCTAssertFalse(mainCoordinator.control(control, textView: textView, doCommandBy: selector))
      XCTAssertFalse(childCoordinator.control(control, textView: textView, doCommandBy: selector))
    }
  }

  func testBothSearchFieldCoordinatorsLeaveControlEditingBindingsUnconsumed() throws {
    var intents: [CommandPaletteNavigationIntent] = []
    let mainField = CommandPaletteSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onNavigation: { intents.append($0) },
      onActions: {}
    )
    let childField = CommandPaletteActionListSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onNavigation: { intents.append($0) }
    )
    let mainCoordinator = mainField.makeCoordinator()
    let childCoordinator = childField.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()
    let controlP = try keyDown(characters: "p", modifierFlags: [.control], keyCode: 35)
    let controlN = try keyDown(characters: "n", modifierFlags: [.control], keyCode: 45)

    mainCoordinator.currentEvent = { controlP }
    childCoordinator.currentEvent = { controlP }
    XCTAssertFalse(
      mainCoordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveUp(_:))))
    XCTAssertFalse(
      childCoordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveUp(_:))))

    mainCoordinator.currentEvent = { controlN }
    childCoordinator.currentEvent = { controlN }
    XCTAssertFalse(
      mainCoordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveDown(_:))))
    XCTAssertFalse(
      childCoordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveDown(_:))))

    XCTAssertEqual(intents.map(navigationIntentName), [])
  }

  func testSearchFieldHandlesModifiedArrowKeyEquivalents() throws {
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteNSTextField()
    field.onNavigation = { intents.append($0) }

    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F700}",
          modifierFlags: [.function, .numericPad, .option],
          keyCode: 126)))
    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F701}",
          modifierFlags: [.function, .numericPad, .option],
          keyCode: 125)))
    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F700}",
          modifierFlags: [.function, .numericPad, .command],
          keyCode: 126)))
    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F701}",
          modifierFlags: [.function, .numericPad, .command],
          keyCode: 125)))

    XCTAssertEqual(
      intents.map(navigationIntentName),
      ["pageUp", "pageDown", "first", "last"]
    )
  }

  func testActionListSearchFieldHandlesModifiedArrowKeyEquivalents() throws {
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteActionListNSTextField()
    field.onNavigation = { intents.append($0) }

    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F700}",
          modifierFlags: [.function, .numericPad, .option],
          keyCode: 126)))
    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F701}",
          modifierFlags: [.function, .numericPad, .option],
          keyCode: 125)))
    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F700}",
          modifierFlags: [.function, .numericPad, .command],
          keyCode: 126)))
    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F701}",
          modifierFlags: [.function, .numericPad, .command],
          keyCode: 125)))

    XCTAssertEqual(
      intents.map(navigationIntentName),
      ["pageUp", "pageDown", "first", "last"]
    )
  }

  func testActionListMonitorHandlesApprovedModifiedArrowsExactlyOnce() throws {
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteActionListNSTextField()
    field.onNavigation = { intents.append($0) }
    let cases: [(String, NSEvent.ModifierFlags, UInt16)] = [
      ("\u{F700}", [.function, .numericPad, .option], 126),
      ("\u{F701}", [.function, .numericPad, .option], 125),
      ("\u{F700}", [.function, .numericPad, .command], 126),
      ("\u{F701}", [.function, .numericPad, .command], 125),
    ]

    for (characters, modifiers, keyCode) in cases {
      let event = try keyDown(
        characters: characters,
        modifierFlags: modifiers,
        keyCode: keyCode
      )
      XCTAssertNil(
        field.handleMonitoredKeyDown(
          event,
          ownsFieldEditor: true,
          isEventWindow: true
        )
      )
    }

    XCTAssertEqual(
      intents.map(navigationIntentName),
      ["pageUp", "pageDown", "first", "last"]
    )
  }

  func testActionListMonitorRequiresOwnedFieldEditorAndEventWindow() throws {
    var callbackCount = 0
    let field = CommandPaletteActionListNSTextField()
    field.onNavigation = { _ in callbackCount += 1 }
    let event = try keyDown(
      characters: "\u{F701}",
      modifierFlags: [.function, .numericPad, .option],
      keyCode: 125
    )

    XCTAssertTrue(
      field.handleMonitoredKeyDown(
        event,
        ownsFieldEditor: false,
        isEventWindow: true
      ) === event
    )
    XCTAssertTrue(
      field.handleMonitoredKeyDown(
        event,
        ownsFieldEditor: true,
        isEventWindow: false
      ) === event
    )
    XCTAssertEqual(callbackCount, 0)
  }

  func testActionListMonitorPassesThroughUnapprovedKeys() throws {
    var callbackCount = 0
    let field = CommandPaletteActionListNSTextField()
    field.onNavigation = { _ in callbackCount += 1 }
    let events = try [
      keyDown(characters: "\u{F701}", modifierFlags: [.function, .numericPad], keyCode: 125),
      keyDown(
        characters: "\u{F701}",
        modifierFlags: [.function, .numericPad, .option, .command],
        keyCode: 125
      ),
      keyDown(
        characters: "\u{F72D}",
        modifierFlags: [.function, .numericPad],
        keyCode: 121
      ),
      keyDown(characters: "k", modifierFlags: [.command], keyCode: 40),
    ]

    for event in events {
      XCTAssertTrue(
        field.handleMonitoredKeyDown(
          event,
          ownsFieldEditor: true,
          isEventWindow: true
        ) === event
      )
    }
    XCTAssertEqual(callbackCount, 0)
  }

  func testActionListSearchFieldDoesNotConsumeUnrelatedKeyEquivalents() throws {
    var intents: [CommandPaletteNavigationIntent] = []
    let field = CommandPaletteActionListNSTextField()
    field.onNavigation = { intents.append($0) }

    XCTAssertFalse(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "k",
          modifierFlags: [.command],
          keyCode: 40)))
    XCTAssertFalse(
      field.performKeyEquivalent(
        with: try keyDown(characters: "a", keyCode: 0)))

    XCTAssertEqual(intents.map(navigationIntentName), [])
  }

  func testBothSearchFieldsDoNotConsumeMixedFnOrUnrelatedKeyEquivalents() throws {
    let mainField = CommandPaletteNSTextField()
    let childField = CommandPaletteActionListNSTextField()
    mainField.onNavigation = { _ in XCTFail("unexpected main navigation") }
    childField.onNavigation = { _ in XCTFail("unexpected child navigation") }
    let events = try [
      keyDown(
        characters: "\u{F700}",
        modifierFlags: [.command, .option],
        keyCode: 126
      ),
      keyDown(
        characters: "\u{F701}",
        modifierFlags: [.shift, .option],
        keyCode: 125
      ),
      keyDown(
        characters: "\u{F700}",
        modifierFlags: [.control, .option],
        keyCode: 126
      ),
      keyDown(
        characters: "\u{F701}",
        modifierFlags: [.shift, .command],
        keyCode: 125
      ),
      keyDown(
        characters: "\u{F72C}",
        modifierFlags: [.function, .numericPad],
        keyCode: 116
      ),
      keyDown(
        characters: "\u{F72D}",
        modifierFlags: [.function, .numericPad],
        keyCode: 121
      ),
      keyDown(characters: "a", keyCode: 0),
    ]

    for event in events {
      XCTAssertFalse(mainField.performKeyEquivalent(with: event))
      XCTAssertFalse(childField.performKeyEquivalent(with: event))
    }
  }

  func testActionListSearchFieldTextChangeUsesChildQueryCallbackOnly() {
    var bindingValue = ""
    var bindingSetCount = 0
    var actionListQueryValues: [String] = []
    let mainQueryValues: [String] = []
    let field = CommandPaletteActionListSearchField(
      text: Binding(
        get: { bindingValue },
        set: { value in
          bindingSetCount += 1
          bindingValue = value
        }),
      onTextChange: { actionListQueryValues.append($0) },
      onSubmit: {},
      onEscape: {},
      onNavigation: { _ in }
    )
    let coordinator = field.makeCoordinator()
    let textField = NSTextField()
    textField.stringValue = "copy"

    coordinator.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: textField)
    )

    XCTAssertEqual(bindingSetCount, 0)
    XCTAssertEqual(actionListQueryValues, ["copy"])
    XCTAssertEqual(mainQueryValues, [])
  }

  private func navigationIntentName(_ intent: CommandPaletteNavigationIntent) -> String {
    switch intent {
    case .previous: "previous"
    case .next: "next"
    case .pageUp: "pageUp"
    case .pageDown: "pageDown"
    case .first: "first"
    case .last: "last"
    }
  }

}
