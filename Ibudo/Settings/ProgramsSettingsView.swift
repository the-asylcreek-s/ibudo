import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage
import Observation
import SwiftUI

/// The open row of the Programs page. Its writes run one after another.
@MainActor @Observable
final class ProgramDraft {
  /// What the fields show. A new program has no id until it is written.
  private(set) var program: TerminalProgram
  /// The program as the file has it. Nil until a new one is written.
  private(set) var saved: TerminalProgram?
  private(set) var error: String?
  /// Stays true once a new program is written, so its row does not move while it is open.
  let isNew: Bool
  private let configuration: AppConfigurationOwner
  @ObservationIgnored private var expected: ConfigurationSourceSnapshot?
  @ObservationIgnored private var discarded = false
  @ObservationIgnored private var lastWrite: Task<Bool, Never>?

  init(_ program: TerminalProgram?, configuration: AppConfigurationOwner) {
    self.program = program ?? TerminalProgram(id: "", name: "", command: "")
    saved = program
    isNew = program == nil
    self.configuration = configuration
  }

  /// A new program is written once it has both.
  var isIncomplete: Bool {
    saved == nil
      && [program.name, program.command].contains {
        $0.trimmingCharacters(in: .whitespaces).isEmpty
      }
  }

  /// Takes the file as it is when editing starts, so a change made outside is never overwritten.
  func beginEditing() {
    guard expected == nil else { return }
    do { expected = try configuration.source() } catch { self.error = error.localizedDescription }
  }

  func edit(_ change: (inout TerminalProgram) -> Void) {
    beginEditing()
    change(&program)
  }

  /// The task is false when the text could not be saved.
  @discardableResult
  func commit() -> Task<Bool, Never> {
    enqueue { await $0.write() }
  }

  @discardableResult
  func remove() -> Task<Bool, Never> {
    enqueue { await $0.delete() }
  }

  func discard() { discarded = true }

  func revert() {
    if let saved { program = saved }
    expected = nil
    error = nil
  }

  func reloadAndRetry() {
    Task {
      await configuration.reloadFiles()
      expected = nil
      error = nil
      beginEditing()
      commit()
    }
  }

  /// False when the program is gone from the config, so its row closes.
  func sync(with programs: [TerminalProgram]) -> Bool {
    guard let saved else {
      // A new program overwrites nothing, so it can start from the file as it is now.
      expected = nil
      return true
    }
    guard let current = programs.first(where: { $0.id == saved.id }) else { return false }
    if program == saved {
      program = current
      self.saved = current
      expected = nil
    }
    return true
  }

  private func enqueue(_ operation: @escaping @MainActor (ProgramDraft) async -> Bool)
    -> Task<Bool, Never>
  {
    let previous = lastWrite
    let next = Task {
      _ = await previous?.value
      return discarded ? true : await operation(self)
    }
    lastWrite = next
    return next
  }

  private func write() async -> Bool {
    guard program != saved, !isIncomplete else {
      error = nil
      return true
    }
    beginEditing()
    guard let expected else { return false }
    let edited = program
    let writing = saved == nil ? withNewID(edited, in: expected) : edited
    let applied: Bool
    do {
      applied = try await configuration.saveProgram(writing, replacing: saved, expected: expected)
    } catch {
      self.error = error.localizedDescription
      return false
    }
    error = applied ? nil : configuration.saveFailureMessage
    // A new program can reach the file without being applied. Saving it again would add another.
    guard applied || configuration.current.config.terminal.programs.contains(writing) else {
      return false
    }
    saved = writing
    if program == edited {
      let programs = configuration.current.config.terminal.programs
      let stored = programs.first { $0.id == writing.id } ?? writing
      program = stored
      saved = stored
      self.expected = nil
    } else {
      // Edited while saving: keep the edit, against the file as saved.
      program = copy(program, id: writing.id)
      self.expected = nil
      beginEditing()
    }
    return applied
  }

  private func delete() async -> Bool {
    if let saved {
      // Removing is about the whole program, so it starts from the file as it is now.
      expected = nil
      beginEditing()
      guard let expected else { return false }
      do {
        guard try await configuration.removeProgram(id: saved.id, expected: expected) else {
          error = configuration.saveFailureMessage
          return false
        }
      } catch {
        self.error = error.localizedDescription
        return false
      }
    }
    discard()
    return true
  }

  private func withNewID(
    _ program: TerminalProgram, in source: ConfigurationSourceSnapshot
  ) -> TerminalProgram {
    let taken = Set(source.loadResult.config.terminal.programs.map(\.id))
    return copy(program, id: ConfigurationSourceEditor.programID(named: program.name, taken: taken))
  }

  private func copy(_ program: TerminalProgram, id: String) -> TerminalProgram {
    TerminalProgram(
      id: id, name: program.name, command: program.command, folder: program.folder,
      openIn: program.openIn, closeOnQuit: program.closeOnQuit)
  }
}

struct ProgramsSettingsView: View {
  let configuration: AppConfigurationOwner
  let navigation: SettingsNavigationModel
  /// Without it no keys show and none can be set.
  let editor: KeybindingsEditor?

  private struct Row: Identifiable {
    let id: String
    let program: TerminalProgram
    var draft: ProgramDraft?
  }

  private var rows: [Row] {
    let draft = navigation.programDraft
    var rows = configuration.current.config.terminal.programs.compactMap { program -> Row? in
      guard program.id == draft?.program.id else { return Row(id: program.id, program: program) }
      return draft?.isNew == true ? nil : Row(id: program.id, program: program, draft: draft)
    }
    if let draft, draft.isNew { rows.append(Row(id: "", program: draft.program, draft: draft)) }
    return rows
  }

  /// Saves fail until the file is there and loads.
  private var configNeedsAttention: Bool {
    !FileManager.default.fileExists(atPath: configuration.current.paths.configURL.path)
      || configuration.current.diagnostics.contains {
        $0.domain == .config && $0.severity != .warning
      }
  }

  var body: some View {
    let edits = editor?.edits
    Section {
      ForEach(rows) { row in
        if let draft = row.draft {
          ProgramEditorRow(
            draft: draft, editor: editor,
            keyRows: draft.saved.flatMap { edits?.rows(opening: $0.id) } ?? [],
            done: { navigation.closeProgram() }, remove: { navigation.removeProgram() }
          )
          .id(ObjectIdentifier(draft))
        } else {
          let first = edits?.rows(opening: row.program.id).first
          programRow(row.program, keys: first?.display(leader: editor?.configuredLeader))
        }
      }
      Button {
        navigation.openProgram(nil, configuration: configuration)
      } label: {
        Label("Add a program", systemImage: "plus")
          .foregroundStyle(IbudoTheme.accent)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .padding(.vertical, IbudoTheme.scaledExtra(4))
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("programs.add")
    } header: {
      SettingsHelpText("Commands you open often, each in its own pane.")
    }
    if configNeedsAttention {
      Section { SettingsSourceFileRow(configuration: configuration, file: .config) }
    }
  }

  private func programRow(_ program: TerminalProgram, keys: ShortcutDisplay?) -> some View {
    Button {
      navigation.openProgram(program, configuration: configuration)
    } label: {
      HStack(spacing: IbudoTheme.scaled(6)) {
        VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
          Text(program.name).lineLimit(1)
          SettingsHelpText(
            [program.command, program.folder].compactMap { $0 }.joined(separator: " · ")
          )
          .lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // With keys beside it, the place has a column of its own, so places line up between rows.
        Text(program.openIn.title).foregroundStyle(IbudoTheme.secondaryText).lineLimit(1)
          .frame(width: editor == nil ? nil : IbudoTheme.scaled(92), alignment: .leading)
        if editor != nil {
          HStack(spacing: 0) {
            if let keys { CommandPaletteShortcutKeys(display: keys) }
          }
          .frame(width: IbudoTheme.scaled(122), alignment: .trailing)
        }
      }
      .contentShape(Rectangle())
      .padding(.vertical, IbudoTheme.scaledExtra(4))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("programs.row.\(program.id)")
  }
}

private struct ProgramEditorRow: View {
  let draft: ProgramDraft
  let editor: KeybindingsEditor?
  /// The keybindings rows that open this program. A new one has none until it is saved.
  let keyRows: [KeybindingRow]
  let done: () -> Void
  let remove: () -> Void
  @FocusState private var focused: Field?
  @FocusState private var focusedKeys: String?
  @State private var removeIsHovered = false

  private enum Field { case name, command, folder }

  var body: some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(10)) {
      Button(action: done) {
        Text(title)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      fields
      if let error = draft.error, !folderIsRefused {
        HStack(alignment: .firstTextBaseline) {
          SettingsHelpText(error, color: IbudoTheme.error).textSelection(.enabled)
          Spacer()
          if draft.program != draft.saved {
            Button(action: draft.reloadAndRetry) {
              Text("Reload and retry").font(IbudoTheme.swiftUIFont(size: 11))
            }
          }
        }
      }
      buttons
    }
    .font(IbudoTheme.swiftUIFont(size: 12))
    .padding(.vertical, IbudoTheme.scaledExtra(4))
    .onAppear { if draft.isNew, draft.saved == nil { focused = .name } }
    .onChange(of: focused) { old, new in
      if old != nil { draft.commit() }
      if new != nil { draft.beginEditing() }
    }
    .onExitCommand { draft.revert() }
    .onChange(of: editor?.focusRequest) { _, id in
      guard let id else { return }
      focusedKeys = id
      editor?.focusRequest = nil
    }
  }

  private var folderIsRefused: Bool {
    draft.error == ConfigurationSourceEditError.programFolderNotAbsolute.localizedDescription
  }

  /// Only Done has a background, so the two do not read as equal choices.
  private var buttons: some View {
    HStack(spacing: IbudoTheme.scaled(14)) {
      Spacer()
      Button(action: remove) {
        Text(draft.isIncomplete ? "Cancel" : "Remove")
          .foregroundStyle(removeIsHovered ? IbudoTheme.foreground : IbudoTheme.secondaryText)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { removeIsHovered = $0 }
      .accessibilityIdentifier("programs.remove")
      Button(action: done) {
        Text("Done").font(IbudoTheme.swiftUIFont(size: 12))
      }
      .accessibilityIdentifier("programs.done")
    }
  }

  /// A cleared name keeps the old title until another one is typed.
  private var title: String {
    if !draft.program.name.isEmpty { return draft.program.name }
    return draft.saved?.name ?? "New program"
  }

  private var fields: some View {
    Grid(
      alignment: .leadingFirstTextBaseline, horizontalSpacing: IbudoTheme.scaled(12),
      verticalSpacing: IbudoTheme.scaled(8)
    ) {
      textRow("Name", field: .name, value: \.name)
      textRow(
        "Command", field: .command, value: \.command,
        placeholder: "What you would type in a terminal")
      textRow(
        "Folder", field: .folder, value: \.folderText, placeholder: "The focused pane's folder",
        refusal: folderIsRefused ? draft.error : nil)
      GridRow {
        Text("Opens in").fixedSize()
        IbudoPopUpButton(
          selection: draft.program.openIn.rawValue,
          options: TerminalProgram.Place.allCases.map { .option($0.rawValue, title: $0.title) },
          sizesToSelection: true, accessibilityLabel: "Opens in",
          accessibilityIdentifier: "programs.openIn"
        ) { value in
          guard let place = TerminalProgram.Place(rawValue: value) else { return }
          draft.edit { $0.openIn = place }
          draft.commit()
        }
        .fixedSize()
      }
      GridRow {
        Text("On quit").fixedSize()
        HStack(alignment: .firstTextBaseline, spacing: IbudoTheme.scaled(10)) {
          IbudoPopUpButton(
            selection: draft.program.closeOnQuit,
            options: [
              .option(true, title: "Close the Pane"), .option(false, title: "Keep the Pane"),
            ],
            sizesToSelection: true, accessibilityLabel: "On quit",
            accessibilityIdentifier: "programs.closeOnQuit"
          ) { value in
            draft.edit { $0.closeOnQuit = value }
            draft.commit()
          }
          if draft.program.closeOnQuit { SettingsHelpText("Stays open after an error.") }
        }
        .fixedSize()
      }
      if let editor { keysRow(editor) }
      if draft.isIncomplete {
        GridRow {
          Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
          SettingsHelpText("It is saved once it has a name and a command.")
        }
      }
    }
  }

  private func keysRow(_ editor: KeybindingsEditor) -> some View {
    let bound = keyRows.filter { $0.entry != nil }
    let note = editor.note.flatMap { note in
      keyRows.contains { $0.id == note.rowID } ? note : nil
    }
    return GridRow {
      Text("Keys").fixedSize()
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(8)) {
        // One under another: side by side they read as one long leader sequence.
        VStack(alignment: .leading, spacing: 0) {
          Group {
            if bound.isEmpty {
              keysButton(keyRows.first, editor: editor)
            } else {
              ForEach(bound) { keysButton($0, editor: editor) }
            }
          }
          // As tall as the recorder, so the form does not move when it opens.
          .frame(minHeight: IbudoTheme.scaled(24))
        }
        if let openID = editor.openID, keyRows.contains(where: { $0.id == openID }),
          let open = editor.open
        {
          KeybindingStrip(editor: editor, open: open, removeTitle: "Remove keys")
        } else if let note {
          KeybindingNoteLine(note: note) { editor.undo() }
        }
      }
    }
  }

  /// The keys of one of the program's rows, or Add keys for a program without any.
  @ViewBuilder private func keysButton(_ row: KeybindingRow?, editor: KeybindingsEditor)
    -> some View
  {
    let open = row?.id == editor.openID ? editor.open : nil
    let leader = editor.configuredLeader
    let display = row?.display(leader: leader)
    let identifier = display == nil ? "programs.keys" : "programs.keys.\(row?.id ?? "")"
    let label =
      open != nil
      ? "Stop recording keys for \(title)"
      : display.map { "Change keys for \(title), now \($0.spokenText)" } ?? "Add keys for \(title)"
    Group {
      if open == nil && display == nil {
        Button {
          record(row, editor: editor)
        } label: {
          Text("Add keys").font(IbudoTheme.swiftUIFont(size: 12))
        }
      } else {
        Button {
          record(row, editor: editor)
        } label: {
          if let open {
            KeybindingKeysBox(open: open, leader: leader)
          } else if let display {
            CommandPaletteShortcutKeys(display: display).contentShape(Rectangle())
          }
        }
        .buttonStyle(.plain)
      }
    }
    .focused($focusedKeys, equals: row?.id ?? "")
    .disabled(draft.isIncomplete || editor.isBroken)
    .accessibilityLabel(label)
    .accessibilityIdentifier(identifier)
  }

  /// A new program has no row until it is saved, and a name being typed is saved first.
  private func record(_ row: KeybindingRow?, editor: KeybindingsEditor) {
    editor.record {
      guard await draft.commit().value, let id = draft.saved?.id else { return nil }
      return row?.id ?? editor.edits?.rows(opening: id).first?.id
    }
  }

  private func textRow(
    _ label: String, field: Field, value: WritableKeyPath<TerminalProgram, String>,
    placeholder: String = "", refusal: String? = nil
  ) -> some View {
    GridRow {
      Text(label).fixedSize()
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(4)) {
        TextField(
          label,
          text: Binding(
            get: { draft.program[keyPath: value] },
            set: { text in draft.edit { $0[keyPath: value] = text } }),
          prompt: Text(placeholder)
        )
        .labelsHidden().textFieldStyle(.roundedBorder)
        .frame(width: IbudoTheme.scaled(300))
        .focused($focused, equals: field)
        .onSubmit { draft.commit() }
        .accessibilityIdentifier("programs.\(label.lowercased())")
        if let refusal {
          SettingsHelpText(refusal, color: IbudoTheme.error).textSelection(.enabled).fixedSize()
        }
      }
    }
  }
}

extension TerminalProgram {
  /// An empty field is no folder.
  fileprivate var folderText: String {
    get { folder ?? "" }
    set { folder = newValue.isEmpty ? nil : newValue }
  }
}
