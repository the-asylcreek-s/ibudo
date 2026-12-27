import Foundation
import IbudoCore

/// A change to the keybindings that are in effect. The editor works out which lines to write.
public struct KeymapEdit: Equatable, Sendable {
  /// Entries as the loaded `IbudoKeymap` has them (`WorkspaceTab` stays `WorkspaceTab`), not as the
  /// resolved shortcut map does, which rewrites old action IDs.
  /// Must list every entry that holds an added trigger in an overlapping context.
  public var removing: [KeymapBindingEntry]
  /// An entry equal to a default lets the default work again instead of writing a copy of it.
  public var adding: [KeymapBindingEntry]

  public init(removing: [KeymapBindingEntry] = [], adding: [KeymapBindingEntry] = []) {
    self.removing = removing
    self.adding = adding
  }
}

public struct KeymapSave: Equatable, Sendable {
  /// Defaults that came back because the line hiding them is gone. Ones listed in `adding` are left out.
  public let returnedDefaults: [KeymapBindingEntry]
  fileprivate let before: SourceFileSnapshot
  fileprivate let after: SourceFileSnapshot
}

public enum KeymapSourceEditError: Error, LocalizedError, Equatable {
  case invalidSource
  case unsafeChange
  case changedSinceSave

  public var errorDescription: String? {
    switch self {
    case .invalidSource: "The keymap file has an error. Open Keymap to fix it, then try again."
    case .unsafeChange: "ibùdó couldn't make this change safely. Open Keymap to edit it."
    case .changedSinceSave: "The keymap changed after that save, so it can't be undone."
    }
  }
}

/// Callers serialize app-owned saves. Revision checks also protect intervening external edits.
public struct KeymapSourceEditor {
  private let fileManager: FileManager
  private let io: SourceFileIO

  public init(fileManager: FileManager = .default) {
    self.init(fileManager: fileManager, beforeCommit: { _ in })
  }

  init(fileManager: FileManager = .default, beforeCommit: @escaping (URL) throws -> Void) {
    self.fileManager = fileManager
    io = SourceFileIO(fileManager: fileManager, beforeCommit: beforeCommit)
  }

  public func apply(_ edit: KeymapEdit, at url: URL) throws -> KeymapSave {
    // A dangling symlink has attributes, so it is not replaced.
    if (try? fileManager.attributesOfItem(atPath: url.path)) == nil {
      try ConfigurationSourceEditor(fileManager: fileManager).createDefaultFile(.keymap, at: url)
    }
    let before: SourceFileSnapshot
    do {
      before = try io.read(from: url)
    } catch ConfigurationSourceEditError.invalidSource {
      throw KeymapSourceEditError.invalidSource
    }
    let old = try load(before.source, url: url, else: .invalidSource)
    guard edit.removing.allSatisfy(old.bindingEntries.contains) else {
      throw ConfigurationSourceEditError.revisionChanged
    }
    try checkTriggersAreFree(edit, in: old)

    let change = try KeymapSourceMutation.apply(edit, to: before.source, url: url)
    let new = try load(change.source, url: url, else: .unsafeChange)
    let returned = try returnedDefaults(
      old: old, new: new, edit: edit, clearedNulls: change.clearedNulls)
    let after = try io.write(change.source, expected: before)
    return KeymapSave(returnedDefaults: returned, before: before, after: after)
  }

  public func undo(_ save: KeymapSave) throws {
    guard let current = try? io.read(from: save.after.url),
      current.targetURL == save.after.targetURL, current.revision.data == save.after.revision.data
    else { throw KeymapSourceEditError.changedSinceSave }
    _ = try io.write(save.before.source, expected: current)
  }

  private func load(_ source: String, url: URL, else error: KeymapSourceEditError) throws
    -> IbudoKeymap
  {
    let result = IbudoKeymapLoader(fileManager: fileManager)
      .loadKeymap(source: source, sourceURL: url, layeredOverDefaults: true)
    guard result.state == .loaded else { throw error }
    return result.keymap
  }

  /// Two bindings on one trigger in overlapping contexts disable each other.
  private func checkTriggersAreFree(_ edit: KeymapEdit, in old: IbudoKeymap) throws {
    let expected = old.bindingEntries.filter { !edit.removing.contains($0) } + edit.adding
    for added in edit.adding
    where expected.contains(where: {
      $0 != added && $0.value != .disabled && $0.trigger == added.trigger
        && $0.context.overlaps(added.context)
    }) {
      throw KeymapSourceEditError.unsafeChange
    }
  }

  /// Throws unless the new keymap means what was asked and nothing else.
  private func returnedDefaults(
    old: IbudoKeymap, new: IbudoKeymap, edit: KeymapEdit, clearedNulls: [KeymapBindingEntry]
  ) throws -> [KeymapBindingEntry] {
    var expected = old.bindingEntries.filter {
      !edit.removing.contains($0) && !clearedNulls.contains($0)
    }
    for added in edit.adding where !expected.contains(added) { expected.append(added) }
    var extra = new.bindingEntries
    for entry in expected {
      guard let index = extra.firstIndex(where: { $0.matches(entry) }) else {
        throw KeymapSourceEditError.unsafeChange
      }
      extra.remove(at: index)
    }

    var returned: [KeymapBindingEntry] = []
    for entry in extra {
      if entry.value == .disabled, edit.removing.contains(where: { $0.trigger == entry.trigger }) {
        continue
      }
      guard IbudoKeymap.defaults.bindingEntries.contains(entry),
        !old.bindingEntries.contains(entry),
        !edit.adding.contains(where: { $0.matches(entry) }), !entry.repeats(anyOf: edit.removing)
      else { throw KeymapSourceEditError.unsafeChange }
      returned.append(entry)
    }

    for group in old.leaderGroups
    where new.hasActiveLeaderBinding(under: group.sequence, in: group.context) {
      guard new.leaderGroups.contains(group) else { throw KeymapSourceEditError.unsafeChange }
    }
    return returned
  }
}
