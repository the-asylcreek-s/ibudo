import IbudoCommands
import IbudoCore
import SwiftUI

struct SnippetsPanelView: View {
  let model: SnippetsPanelModel
  @Binding var state: SnippetsPanelState
  let dispatch: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  let refresh: () -> Void
  var allowsPaste = true
  var unavailableActions: Set<ActionID> = []

  var body: some View {
    VStack(spacing: 0) {
      SnippetsPanelToolbar(
        state: $state, allowsCreate: !unavailableActions.contains("snippet.create"))

      switch model.content(query: state.query) {
      case .loading:
        SnippetsPanelMessage(title: "Loading snippets").transition(ChromeMotion.fade)
      case .failed(let message):
        SnippetsPanelMessage(title: message).transition(ChromeMotion.fade)
      case .empty:
        SnippetsPanelEmptyState(
          model: model, create: { state.beginCreate() },
          allowsCreate: !unavailableActions.contains("snippet.create")
        ).transition(ChromeMotion.fade)
      case .rows(let snippets):
        SnippetsPanelRows(
          snippets: snippets,
          selectedSnippetID: state.selectedSnippetID,
          select: { state.selectSnippet($0) },
          paste: allowsPaste ? { state.pasteSnippet($0, model: model, dispatch: dispatch) } : nil,
          copy: { state.copySnippet($0, model: model, dispatch: dispatch) },
          edit: { state.editSnippet($0, model: model, dispatch: dispatch) },
          delete: {
            state.deleteSnippet($0, model: model, dispatch: dispatch, refresh: refresh)
          },
          unavailableActions: unavailableActions
        )
        .transition(ChromeMotion.fade)
      }

      if state.editor == nil, state.pendingDeleteConfirmation == nil,
        let failureMessage = state.failureMessage
      {
        SnippetsPanelFailure(message: failureMessage)
      }
    }
    .disabled(state.isDispatching)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // Keyed on the unfiltered list so adds and deletes animate but typing a filter does not.
    .chromeAnimation(ChromeMotion.standard, value: model.snippets.map(\.id))
  }
}

private struct SnippetsPanelToolbar: View {
  @Binding var state: SnippetsPanelState
  let allowsCreate: Bool

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "ellipsis.curlybraces")
          .font(IbudoTheme.iconFont(size: AppChromeStyle.toolbarIconSize, weight: .medium))
          .foregroundStyle(AppChromeStyle.secondaryText)

        Text("Snippets")
          .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
          .foregroundStyle(AppChromeStyle.secondaryText)

        Spacer(minLength: 0)

        Button {
          state.beginCreate()
        } label: {
          Image(systemName: "plus")
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Create snippet")
        .disabled(!allowsCreate)
        .pointingHandCursor()
      }

      TextField("Filter", text: $state.query)
        .textFieldStyle(.plain)
        .font(AppChromeStyle.bodyFont(size: 12))
        .padding(.horizontal, 7)
        .frame(height: AppChromeStyle.controlHeight)
        .background(AppChromeStyle.disabledControlFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 8)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

private struct SnippetsPanelRows: View {
  let snippets: [Snippet]
  let selectedSnippetID: SnippetID?
  let select: (SnippetID) -> Void
  let paste: ((SnippetID) -> Void)?
  let copy: (SnippetID) -> Void
  let edit: (SnippetID) -> Void
  let delete: (SnippetID) -> Void
  let unavailableActions: Set<ActionID>

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(snippets, id: \.id) { snippet in
          SnippetsPanelRow(
            snippet: snippet,
            isSelected: snippet.id == selectedSnippetID,
            select: { select(snippet.id) },
            paste: paste.map { paste in { paste(snippet.id) } },
            copy: { copy(snippet.id) },
            edit: { edit(snippet.id) },
            delete: { delete(snippet.id) },
            unavailableActions: unavailableActions
          )
        }
      }
    }
  }
}

private struct SnippetsPanelRow: View {
  let snippet: Snippet
  let isSelected: Bool
  let select: () -> Void
  let paste: (() -> Void)?
  let copy: () -> Void
  let edit: () -> Void
  let delete: () -> Void
  let unavailableActions: Set<ActionID>
  @State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button(action: select) {
        VStack(alignment: .leading, spacing: 3) {
          Text(snippet.title)
            .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
            .foregroundStyle(AppChromeStyle.primaryText)
            .lineLimit(1)

          Text(snippet.body)
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .buttonStyle(.plain)

      HStack(spacing: 6) {
        if let paste {
          SnippetsPanelIconButton(symbolName: "text.insert", label: "Paste snippet", action: paste)
        }
        SnippetsPanelIconButton(symbolName: "doc.on.doc", label: "Copy snippet", action: copy)
          .disabled(unavailableActions.contains("snippet.copy"))
        SnippetsPanelIconButton(symbolName: "pencil", label: "Edit snippet", action: edit)
          .disabled(unavailableActions.contains("snippet.edit"))
        SnippetsPanelIconButton(symbolName: "trash", label: "Delete snippet", action: delete)
          .disabled(unavailableActions.contains("snippet.delete"))
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
      .opacity(showsActions ? 1 : 0)
      .allowsHitTesting(showsActions)
      .accessibilityHidden(!showsActions)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 8)
    .background(isSelected ? AppChromeStyle.selectedFill : Color.clear)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
  }

  private var showsActions: Bool {
    isHovered || isSelected
  }
}

struct SnippetsPanelEditorView: View {
  let editor: SnippetsPanelEditor
  let failureMessage: String?
  let updateDraft: (String, String) -> Void
  let save: () -> Void
  let cancel: () -> Void
  @State private var title: String
  @State private var bodyText: String

  init(
    editor: SnippetsPanelEditor,
    failureMessage: String?,
    updateDraft: @escaping (String, String) -> Void,
    save: @escaping () -> Void,
    cancel: @escaping () -> Void
  ) {
    self.editor = editor
    self.failureMessage = failureMessage
    self.updateDraft = updateDraft
    self.save = save
    self.cancel = cancel
    _title = State(initialValue: editor.title)
    _bodyText = State(initialValue: editor.body)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(editorTitle)
          .font(AppChromeStyle.labelFont(size: 13, weight: .semibold))
          .foregroundStyle(AppChromeStyle.primaryText)

        Spacer(minLength: 0)
      }
      .padding(.horizontal, Self.sheetPadding)
      .padding(.vertical, Self.sheetVerticalPadding)
      .overlay(alignment: .bottom) {
        SeparatorLine(axis: .horizontal)
      }

      VStack(alignment: .leading, spacing: 10) {
        TextField("Title", text: $title)
          .textFieldStyle(.plain)
          .font(AppChromeStyle.bodyFont(size: 12))
          .padding(.horizontal, 8)
          .frame(height: AppChromeStyle.controlHeight)
          .background(AppChromeStyle.disabledControlFill)
          .clipShape(RoundedRectangle(cornerRadius: Self.sheetInputCornerRadius))
          .onChange(of: title) { _, value in updateDraft(value, bodyText) }

        TextEditor(text: $bodyText)
          .font(AppChromeStyle.bodyFont(size: 12))
          .frame(minHeight: 88, maxHeight: 120)
          .scrollContentBackground(.hidden)
          .background(AppChromeStyle.disabledControlFill)
          .overlay(alignment: .topLeading) {
            if bodyText.isEmpty {
              Text("Body")
                .font(AppChromeStyle.bodyFont(size: 12))
                .foregroundStyle(AppChromeStyle.secondaryText)
                .padding(.leading, 5)
                .allowsHitTesting(false)
            }
          }
          .clipShape(RoundedRectangle(cornerRadius: Self.sheetInputCornerRadius))
          .accessibilityLabel("Body")
          .onChange(of: bodyText) { _, value in updateDraft(title, value) }

        if let failureMessage {
          Text(failureMessage)
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(IbudoTheme.accent)
            .lineLimit(2)
        }
      }
      .padding(Self.sheetPadding)

      HStack(spacing: 8) {
        Spacer(minLength: 0)

        Button("Save", action: save)
          .buttonStyle(SnippetsPanelEditorFooterButtonStyle(intent: .primary))
        Button("Cancel", action: cancel)
          .buttonStyle(SnippetsPanelEditorFooterButtonStyle(intent: .secondary))
      }
      .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      .padding(.horizontal, Self.sheetPadding)
      .padding(.vertical, Self.sheetVerticalPadding)
      .overlay(alignment: .top) {
        SeparatorLine(axis: .horizontal)
      }
    }
  }

  private static let sheetPadding: CGFloat = 12
  private static let sheetVerticalPadding: CGFloat = 11
  private static let sheetInputCornerRadius: CGFloat = 2.5

  private var editorTitle: String {
    switch editor {
    case .creating:
      "Create Snippet"
    case .editing:
      "Edit Snippet"
    }
  }
}

private struct SnippetsPanelEditorFooterButtonStyle: ButtonStyle {
  enum Intent {
    case primary
    case secondary
  }

  let intent: Intent

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(foreground)
      .padding(.horizontal, 12)
      .frame(height: 26)
      .background(background(isPressed: configuration.isPressed))
      .overlay {
        RoundedRectangle(cornerRadius: 3)
          .strokeBorder(stroke, lineWidth: 1)
      }
      .clipShape(RoundedRectangle(cornerRadius: 3))
      .contentShape(RoundedRectangle(cornerRadius: 3))
  }

  private var foreground: Color {
    switch intent {
    case .primary:
      IbudoTheme.background
    case .secondary:
      AppChromeStyle.secondaryText
    }
  }

  private func background(isPressed: Bool) -> Color {
    switch intent {
    case .primary:
      IbudoTheme.accent.opacity(isPressed ? 0.68 : 0.82)
    case .secondary:
      IbudoTheme.foreground.opacity(isPressed ? 0.11 : 0.065)
    }
  }

  private var stroke: Color {
    switch intent {
    case .primary:
      IbudoTheme.accent.opacity(0.95)
    case .secondary:
      IbudoTheme.foreground.opacity(0.16)
    }
  }
}

private struct SnippetsPanelEmptyState: View {
  let model: SnippetsPanelModel
  let create: () -> Void
  let allowsCreate: Bool

  var body: some View {
    VStack(spacing: 8) {
      Spacer(minLength: 0)
      Text(model.emptyStateTitle)
        .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
        .foregroundStyle(AppChromeStyle.secondaryText)
      Button(model.emptyStateActionTitle, action: create)
        .buttonStyle(.borderless)
        .disabled(!allowsCreate)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct SnippetsPanelMessage: View {
  let title: String

  var body: some View {
    VStack(spacing: 8) {
      Spacer(minLength: 0)
      Text(title)
        .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .multilineTextAlignment(.center)
        .lineLimit(2)
      Spacer(minLength: 0)
    }
    .padding(AppChromeStyle.innerPadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct SnippetsPanelFailure: View {
  let message: String

  var body: some View {
    Text(message)
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(IbudoTheme.accent)
      .lineLimit(2)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .top) {
        SeparatorLine(axis: .horizontal)
      }
  }
}

private struct SnippetsPanelIconButton: View {
  let symbolName: String
  let label: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbolName)
        .font(IbudoTheme.iconFont(size: 11, weight: .medium))
        .frame(width: 22, height: 20)
    }
    .buttonStyle(.plain)
    .foregroundStyle(AppChromeStyle.secondaryText)
    .accessibilityLabel(label)
    .pointingHandCursor()
  }
}
