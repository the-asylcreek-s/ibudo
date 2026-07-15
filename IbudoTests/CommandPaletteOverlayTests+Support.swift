import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import SwiftUI
import XCTest

@testable import IbudoAppShell

extension CommandPaletteOverlayTests {
  func keyDown(
    characters: String,
    modifierFlags: NSEvent.ModifierFlags = [],
    keyCode: UInt16
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifierFlags,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
      ))
  }
}
